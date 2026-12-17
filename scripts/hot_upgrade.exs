# Run via scripts/test_hot_upgrade.sh. Never replace modules in the regular test VM.
ExUnit.start()

defmodule LockedUpgradeTest do
  use ExUnit.Case
  alias TypeSafe.{Client, H2Server, TestServer}

  @fixtures Path.expand("../test/fixtures", __DIR__)
  @client ~w(typesafe_ai)
  @dependencies ~w(hpax mint telemetry)
  @single_chunk 40_000

  defmodule DelayedSend do
    # Deliver the actual TLS bytes but hold Mint's return to its caller.
    def send(socket, bytes) do
      :ok = Mint.Core.Transport.SSL.send(socket, bytes)

      receive do
        :continue -> :ok
      after
        5_000 -> raise "upgrade timed out during send"
      end
    end

    defdelegate setopts(socket, opts), to: Mint.Core.Transport.SSL
  end

  test "live clients survive atomic and staged upgrades between locked releases" do
    [build, scenario] = System.argv()
    {:ok, _} = Application.ensure_all_started(:typesafe_ai)
    clients = warm(:http2)
    http1 = warm(:http1)

    # Exercise every existing worker between loads. The first stage upgrades
    # the routing entries while the connections still use the old dependencies.
    if String.starts_with?(scenario, "staged") do
      load_release(build, @client)
      check_clients(clients, http1, :reuse)
    end

    pending =
      if scenario in ["busy", "response", "staged_busy", "staged_response"],
        do: Enum.map(clients, &fill_connections/1),
        else: []

    clients = upgrade(build, scenario, clients, http1)

    for batch <- pending, do: resume_pending(batch, scenario)
    check_results(pending)

    reuse = scenario in ["client_only", "lookup_client", "early_old"]
    check_clients(clients, http1, if(reuse, do: :reuse, else: :replace))

    if scenario in ["early_old", "early_new"] do
      for {client, sockets} <- http1, do: check_early_response(client, map_size(sockets))
    end
  end

  # Block a genuine 0.1.1 caller inside GenServer.whereis/1 until a caller
  # running the new pool code has used the same registration.
  def whereis_name({owner, pid}) do
    pause(owner)
    pid
  end

  defp upgrade(build, scenario, clients, http1)
       when scenario in ["lookup_client", "lookup_full"] do
    pending =
      for {client, _} <- http1 do
        task = evaluate({:via, __MODULE__, {self(), client}}, "old caller")
        await_workers([task.pid])
        {client, task}
      end

    load_release(
      build,
      if(scenario == "lookup_client", do: @client, else: @client ++ @dependencies)
    )

    for {client, task} <- pending do
      assert {:ok, _} = Task.await(evaluate(client, "new caller"))
      send(task.pid, :continue)
      assert {:ok, _} = Task.await(task)
    end

    clients
  end

  defp upgrade(build, "staged_split", clients, http1) do
    # An HPAX-only load changes the compression tables inside the same Mint struct.
    load_release(build, ["hpax"])
    check_pools(http1, :http1, :reuse)
    check_pools(clients, :http2, :replace)

    clients =
      for {client, sockets} <- clients do
        {client, sockets(client, map_size(sockets))}
      end

    load_release(build, ["mint", "telemetry"])
    clients
  end

  defp upgrade(build, "staged_dispatch", clients, http1) do
    # Pause after admission but before Mint sees the first long-context header.
    event = [:typesafe, :request, :start]
    :ok = :telemetry.attach(:during_dispatch, event, &__MODULE__.pause_start/4, self())

    tasks =
      for {client, sockets} <- clients ++ http1,
          _ <- sockets,
          do: evaluate(client, "new header", long_context: true)

    workers = for {_, sockets} <- clients ++ http1, {worker, _} <- sockets, do: worker
    await_workers(workers)
    :ok = :telemetry.detach(:during_dispatch)
    load_release(build, @dependencies)
    for worker <- workers, do: send(worker, :continue)
    for {_, sockets} <- clients, _ <- sockets, do: respond("new header")
    for task <- tasks, do: assert({:ok, _} = Task.await(task))
    clients
  end

  defp upgrade(build, "staged_send", clients, _http1) do
    workers = for {_, sockets} <- clients, {worker, _} <- sockets, do: worker

    for worker <- workers do
      :sys.replace_state(worker, fn state ->
        put_in(state.conn.transport, DelayedSend)
      end)
    end

    # GET completes in a single send. The server has received it, but the
    # worker has no stream ref yet. A retry would deliver a second GET.
    tasks =
      for {client, sockets} <- clients,
          _ <- sockets,
          do: Task.async(TypeSafe, :list_models, [client])

    for _ <- tasks do
      assert_receive {:h2_request, _, _, headers, ""}, 3_000
      assert {":method", "GET"} in headers
    end

    load_release(build, @dependencies)
    for worker <- workers, do: send(worker, :continue)
    for task <- tasks, do: assert({:error, %{kind: :transport}} = Task.await(task))
    clients
  end

  defp upgrade(build, "atomic_busy", clients, _http1) do
    pending = Enum.map(clients, &fill_connections(&1, false))
    modules = atomic_modules(build)

    # Neither a new request nor a socket event will wake these workers.
    # The loader must trigger retirement and restart queued work itself.
    :ok = apply(TypeSafe.Upgrade, :atomic_load, [modules])
    check_results(pending)
    clients
  end

  defp upgrade(build, scenario, clients, _http1)
       when scenario in ["staged_decode", "atomic_decode"] do
    # Mint logs each frame synchronously inside stream/2, before HPAX.decode/2.
    # Gate that point without replacing or modifying either locked dependency.
    pending = Enum.map(clients, &fill_connections(&1, false))
    workers = Enum.flat_map(pending, &elem(&1, 0))
    :ok = :logger.set_primary_config(:level, :debug)
    :ok = :logger.add_primary_filter(:during_decode, {&__MODULE__.pause_headers/2, self()})

    for worker <- workers do
      :sys.replace_state(worker, fn state ->
        %{state | conn: Mint.HTTP2.put_log(state.conn, true)}
      end)
    end

    # Keep atomic-upgrade streams open after HEADERS. Finishing a response
    # here could dispatch the queued request before the old callback returns.
    body = if scenario == "staged_decode", do: TestServer.success()

    for {_, active, _} <- pending,
        {_, server, stream} <- active,
        do: send(server, {:indexed_response, stream, body})

    await_workers(workers)
    :ok = :logger.remove_primary_filter(:during_decode)

    if scenario == "atomic_decode" do
      atomic_decode(build, clients, workers, pending)
    else
      load_release(build, @dependencies)
      for worker <- workers, do: send(worker, :continue)
      check_results(pending)
    end

    clients
  end

  defp upgrade(build, scenario, clients, _http1) do
    apps =
      case scenario do
        mode when mode in ["client_only", "early_old"] -> @client
        "early_new" -> @dependencies ++ @client
        mode when mode in ["staged", "staged_busy", "staged_response"] -> @dependencies
        mode when mode in ["idle", "busy", "response", "staged_full"] -> @dependencies ++ @client
      end

    load_release(build, apps)
    clients
  end

  defp atomic_modules(build) do
    modules = release_modules(build, @dependencies ++ @client)
    {{TypeSafe.Upgrade, path, beam}, batch} = List.keytake(modules, TypeSafe.Upgrade, 0)
    {:module, TypeSafe.Upgrade} = :code.load_binary(TypeSafe.Upgrade, path, beam)
    batch
  end

  defp atomic_decode(build, clients, workers, pending) do
    modules = atomic_modules(build)
    old = HPAX.Table.module_info(:md5)
    upgrade = Task.async(TypeSafe.Upgrade, :atomic_load, [modules])

    # Calls submitted while the original workers are inside Mint must
    # survive alongside the already admitted queue on each connection.
    incoming = for {client, sockets} <- clients, _ <- sockets, do: evaluate(client, "during")
    for worker <- workers, do: await_message(worker, &match?({:"$gen_call", _, _}, &1))

    # Release each old callback only once the loader is waiting for it.
    for worker <- Enum.sort(workers) do
      await_message(worker, &match?({:system, _, :get_status}, &1))
      assert HPAX.Table.module_info(:md5) == old
      send(worker, :continue)
    end

    assert :ok = Task.await(upgrade)
    refute HPAX.Table.module_info(:md5) == old
    check_results(pending, incoming)
  end

  defp await_message(worker, match) do
    assert Enum.any?(1..300, fn _ ->
             Process.sleep(5)
             {:messages, messages} = Process.info(worker, :messages)
             Enum.any?(messages, match)
           end)
  end

  def pause_start(_, _, _, owner), do: pause(owner)

  def pause_headers(%{msg: {:string, "Received frame: HEADERS" <> _}}, owner) do
    pause(owner)
    :stop
  end

  def pause_headers(_, _), do: :ignore

  defp pause(owner) do
    send(owner, {:paused, self()})

    receive do
      :continue -> :ok
    after
      5_000 -> raise "upgrade timed out"
    end
  end

  defp await_workers(workers) do
    for worker <- workers, do: assert_receive({:paused, ^worker}, 3_000)
  end

  defp check_clients(clients, http1, expectation) do
    check_pools(clients, :http2, expectation)
    check_pools(http1, :http1, expectation)
    refute_received {:h2_request, _, _, _, _}
  end

  defp check_pools(clients, protocol, expectation) do
    for {client, sockets} <- clients do
      exercise(client, map_size(sockets), protocol, "after")
      assert Process.alive?(client)
      for {worker, socket} <- sockets, do: check_socket(worker, socket, expectation)
    end
  end

  defp check_socket(worker, previous, expectation) do
    assert Process.alive?(worker)
    current = Mint.HTTP.get_socket(:sys.get_state(worker).conn)

    if expectation == :reuse do
      assert current == previous
    else
      refute current == previous
    end
  end

  defp start_fixture(:http1) do
    owner = self()

    handler = fn request ->
      if byte_size(request.body) >= @single_chunk or
           JSON.decode!(request.body)["state"] == "follow-up" do
        send(owner, {:completed, self()})
      end

      {:reply, 200, TestServer.success(), []}
    end

    opts = [handler: handler, before_body: &before_body(owner, &1, &2)]
    start_supervised!(Supervisor.child_spec({TestServer, opts}, id: :http1))
  end

  defp start_fixture(:http2) do
    owner = self()

    start_supervised!(
      {TestServer,
       transport: :ssl,
       socket_options: [
         certfile: String.to_charlist(Path.join(@fixtures, "server-cert.pem")),
         keyfile: String.to_charlist(Path.join(@fixtures, "server-key.pem")),
         alpn_preferred_protocols: ["h2"]
       ],
       handler: {:raw, fn transport, socket -> H2Server.serve(transport, socket, owner) end}}
    )
  end

  defp before_body(owner, socket, size) when size >= @single_chunk do
    send(owner, {:upload_started, self()})

    receive do
      {:reply, bytes, result} ->
        :ok = :gen_tcp.send(socket, bytes)
        result
    after
      5_000 -> raise "missing early response"
    end
  end

  defp before_body(_, _, _), do: :ok

  defp early_reply(bytes, result \\ :answered) do
    assert_receive {:upload_started, server}, 3_000
    send(server, {:reply, bytes, result})
    server
  end

  defp follow_up(client) do
    assert {:ok, _} = Task.await(evaluate(client, "follow-up", retry: [max_attempts: 1]))
    assert_receive {:completed, peer}
    peer
  end

  defp assert_prioritized(sockets) do
    for {worker, socket} <- sockets do
      assert_receive {:response_prioritized, ^worker, ^socket}
    end
  end

  defp reject_uploads(client, size, bytes) do
    state = :binary.copy("a", bytes)

    for _ <- 1..size do
      task = evaluate(client, state, retry: [max_attempts: 1])
      peer = early_reply("HTTP/1.1 413 Too Large\r\nContent-Length: 0\r\n\r\n")
      assert {:error, %{kind: :http, status: 413}} = Task.await(task)
      peer
    end
  end

  defp check_early_response(client, size) do
    initial = sockets(client, size)
    workers = Map.keys(initial)
    for worker <- workers, do: TestServer.prioritize_response(worker)

    # A one-chunk upload finishes inline. Its 413 must be the only final
    # response, and the next request should reuse the same connection.
    completed = reject_uploads(client, size, @single_chunk)
    for peer <- completed, do: assert(^peer = follow_up(client))
    assert sockets(client, size) == initial
    refute_received {:response_prioritized, _, _}
    refute_received {:completed, _}

    # Each accepted socket has its own fixture process. Compare those peers
    # in round-robin order, with transport retries disabled on every call.
    rejected = reject_uploads(client, size, 200_000)
    assert_prioritized(initial)
    fresh = for _ <- workers, do: follow_up(client)
    assert Enum.uniq(fresh) == fresh
    assert Enum.all?(fresh, &(&1 not in rejected))

    # The retry gets a new connection. Continue must let the entire body
    # arrive on that socket and allow another evaluation to reuse it.
    before_retry = sockets(client, size)
    large = :binary.copy("a", 200_000)

    retried =
      for previous <- fresh do
        task = evaluate(client, large, retry: [max_attempts: 2, retry_transport: false])

        assert ^previous =
                 early_reply("HTTP/1.1 429 Busy\r\nRetry-After: 0\r\nContent-Length: 0\r\n\r\n")

        peer = early_reply("HTTP/1.1 100 Continue\r\n\r\n", :ok)
        refute peer == previous
        assert {:ok, _} = Task.await(task)
        assert_receive {:completed, ^peer}
        peer
      end

    assert_prioritized(before_retry)
    after_retry = sockets(client, size)
    assert_prioritized(after_retry)
    for peer <- retried, do: assert(^peer = follow_up(client))
    assert sockets(client, size) == after_retry
    for worker <- workers, do: assert(Process.alive?(worker))
    refute_received :response_priority_failed
  end

  defp warm(protocol) do
    server = start_fixture(protocol)

    tls =
      if protocol == :http2,
        do: [cacertfile: String.to_charlist(Path.join(@fixtures, "ca.pem"))],
        else: []

    for size <- [1, 4] do
      options = [
        api_key: "fixture",
        base_url: TestServer.url(server),
        pool_size: size,
        protocols: [protocol],
        max_concurrency: 1,
        # Test both the default and an explicit opt-in to transport retries.
        retry: [retry_transport: size > 1, base_delay: 0, max_delay: 0],
        transport_opts: tls
      ]

      client = start_supervised!(Supervisor.child_spec({Client, options}, id: {protocol, size}))
      exercise(client, size, protocol, "before")
      {client, sockets(client, size)}
    end
  end

  defp exercise(client, size, protocol, state) do
    for _ <- 1..size do
      task = evaluate(client, state)
      if protocol == :http2, do: respond(state)
      assert {:ok, _} = Task.await(task)
    end
  end

  defp sockets(client, size) do
    workers =
      if size == 1, do: [client], else: Enum.map(Supervisor.which_children(client), &elem(&1, 1))

    Map.new(workers, fn worker -> {worker, Mint.HTTP.get_socket(:sys.get_state(worker).conn)} end)
  end

  defp evaluate(client, state, opts \\ []) do
    Task.async(fn ->
      TypeSafe.system_one(
        client,
        [state: state, questions: %{"check" => TypeSafe.noul("?")}] ++ opts
      )
    end)
  end

  defp respond(expected) do
    assert_receive {:h2_request, server, stream, _, body}, 3000
    assert JSON.decode!(body)["state"] == expected
    send(server, {:respond, stream, TestServer.success()})
  end

  defp fill_connections({client, sockets}, suspend \\ true) do
    # One request per worker has reached the server. One more per worker
    # is admitted but cannot yet have reached the wire.
    active =
      for _ <- sockets do
        task = evaluate(client, "sent")
        assert_receive {:h2_request, server, stream, _, body}, 3000
        assert JSON.decode!(body)["state"] == "sent"
        {task, server, stream}
      end

    queued = for _ <- sockets, do: evaluate(client, "queued")
    workers = Map.keys(sockets)

    for worker <- workers do
      assert Enum.any?(1..200, fn _ ->
               Process.sleep(5)
               map_size(:sys.get_state(worker).requests) == 2
             end)

      if suspend, do: :ok = :sys.suspend(worker)
    end

    {workers, active, queued}
  end

  defp resume_pending({workers, active, _queued}, scenario) do
    case scenario do
      mode when mode in ["busy", "staged_busy"] ->
        for worker <- workers, do: :ok = :sys.change_code(worker, Client, "0.1.1", [])

      mode when mode in ["response", "staged_response"] ->
        # A response can be the first message after a plain module replacement.
        for {_, server, stream} <- active,
            do: send(server, {:respond, stream, TestServer.success()})
    end

    for worker <- workers, do: :ok = :sys.resume(worker)
  end

  defp check_results(pending, incoming \\ []) do
    for {_, active, _} <- pending,
        {task, _, _} <- active,
        do: assert({:error, %{kind: :transport}} = Task.await(task))

    # All workers reconnect concurrently. Requests can arrive in any order.
    queued = Enum.flat_map(pending, &elem(&1, 2))
    tasks = queued ++ incoming

    states =
      for _ <- tasks do
        assert_receive {:h2_request, server, stream, _, body}, 3_000
        send(server, {:respond, stream, TestServer.success()})
        JSON.decode!(body)["state"]
      end

    assert Enum.count(states, &(&1 == "queued")) == length(queued)
    assert Enum.count(states, &(&1 == "during")) == length(incoming)
    for task <- tasks, do: assert({:ok, _} = Task.await(task))
  end

  defp load_release(build, apps) do
    :ok = :code.atomic_load(release_modules(build, apps))
  end

  defp release_modules(build, apps) do
    modules =
      for app <- apps,
          file <- Path.wildcard(Path.join([build, app, "ebin", "*.beam"])) do
        {String.to_atom(Path.basename(file, ".beam")), String.to_charlist(file), File.read!(file)}
      end

    # A second full load needs room for the next client code version.
    for {module, _, _} <- modules, do: assert(:code.soft_purge(module))
    modules
  end
end
