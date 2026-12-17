# Run via scripts/test_hot_upgrade.sh. Never replace modules in the regular test VM.
ExUnit.start()

defmodule LockedUpgradeTest do
  use ExUnit.Case
  alias TypeSafe.{Client, H2Server, TestServer}

  @fixtures Path.expand("../test/fixtures", __DIR__)
  @client ~w(typesafe_ai)
  @dependencies ~w(hpax mint telemetry)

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

    for batch <- pending, do: check_pending(batch, scenario)

    check_clients(clients, http1, if(scenario == "client_only", do: :reuse, else: :replace))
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

  defp upgrade(build, scenario, clients, _http1) do
    apps =
      case scenario do
        "client_only" -> @client
        mode when mode in ["staged", "staged_busy", "staged_response"] -> @dependencies
        mode when mode in ["idle", "busy", "response", "staged_full"] -> @dependencies ++ @client
      end

    load_release(build, apps)
    clients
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
    handler = fn _ -> {:reply, 200, TestServer.success(), []} end
    start_supervised!(Supervisor.child_spec({TestServer, handler: handler}, id: :http1))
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

  defp evaluate(client, state) do
    Task.async(fn ->
      TypeSafe.system_one(client, state: state, questions: %{"check" => TypeSafe.noul("?")})
    end)
  end

  defp respond(expected) do
    assert_receive {:h2_request, server, stream, _, body}, 3000
    assert JSON.decode!(body)["state"] == expected
    send(server, {:respond, stream, TestServer.success()})
  end

  defp fill_connections({client, sockets}) do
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

      :ok = :sys.suspend(worker)
    end

    {workers, active, queued}
  end

  defp check_pending({workers, active, queued}, scenario) do
    case scenario do
      mode when mode in ["busy", "staged_busy"] ->
        for worker <- workers, do: :ok = :sys.change_code(worker, Client, "0.1.1", [])

      mode when mode in ["response", "staged_response"] ->
        # A response can be the first message after a plain module replacement.
        for {_, server, stream} <- active,
            do: send(server, {:respond, stream, TestServer.success()})
    end

    for worker <- workers, do: :ok = :sys.resume(worker)
    for {task, _, _} <- active, do: assert({:error, %{kind: :transport}} = Task.await(task))
    for _ <- queued, do: respond("queued")
    for task <- queued, do: assert({:ok, _} = Task.await(task))
  end

  defp load_release(build, apps) do
    modules =
      for app <- apps,
          file <- Path.wildcard(Path.join([build, app, "ebin", "*.beam"])) do
        {String.to_atom(Path.basename(file, ".beam")), String.to_charlist(file), File.read!(file)}
      end

    # A second full load needs room for the next client code version.
    for {module, _, _} <- modules, do: assert(:code.soft_purge(module))
    :ok = :code.atomic_load(modules)
  end
end
