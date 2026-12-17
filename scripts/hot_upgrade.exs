# Run via scripts/test_hot_upgrade.sh. Never replace modules in the regular test VM.
ExUnit.start()

defmodule LockedUpgradeTest do
  use ExUnit.Case
  alias TypeSafe.{Client, H2Server, TestServer}

  @fixtures Path.expand("../test/fixtures", __DIR__)

  test "live clients survive replacing the entire locked runtime stack" do
    [build, scenario] = System.argv()
    {:ok, _} = Application.ensure_all_started(:typesafe_ai)
    server = start_fixture()
    clients = for size <- [1, 4], do: warm(server, size)
    {http1, previous} = warm_http1()

    pending =
      if scenario in ["busy", "response"], do: Enum.map(clients, &fill_connections/1), else: []

    load_release(build, scenario)

    for batch <- pending, do: check_pending(batch, scenario)

    assert {:ok, _} = Task.await(evaluate(http1, "after"))
    check_socket(http1, previous, scenario)

    for {client, sockets} <- clients do
      for _ <- sockets do
        task = evaluate(client, "after")
        respond("after")
        assert {:ok, _} = Task.await(task)
      end

      assert Process.alive?(client)

      for {worker, socket} <- sockets, do: check_socket(worker, socket, scenario)
    end

    refute_received {:h2_request, _, _, _, _}
  end

  defp check_socket(worker, previous, scenario) do
    assert Process.alive?(worker)
    current = Mint.HTTP.get_socket(:sys.get_state(worker).conn)

    if scenario == "client_only" do
      assert current == previous
    else
      refute current == previous
    end
  end

  defp warm_http1 do
    handler = fn _ -> {:reply, 200, TestServer.success(), []} end
    server = start_supervised!(Supervisor.child_spec({TestServer, handler: handler}, id: :http1))

    client =
      start_supervised!(
        {Client, api_key: "fixture", base_url: TestServer.url(server), protocols: [:http1]}
      )

    assert {:ok, _} = Task.await(evaluate(client, "before"))
    {client, Mint.HTTP.get_socket(:sys.get_state(client).conn)}
  end

  defp start_fixture do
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

  defp warm(server, size) do
    spec =
      {
        Client,
        # Test both the default and an explicit opt-in to transport retries.
        api_key: "fixture",
        base_url: TestServer.url(server),
        pool_size: size,
        protocols: [:http2],
        max_concurrency: 1,
        retry: [retry_transport: size > 1, base_delay: 0, max_delay: 0],
        transport_opts: [cacertfile: String.to_charlist(Path.join(@fixtures, "ca.pem"))]
      }

    client = start_supervised!(Supervisor.child_spec(spec, id: size))

    for _ <- 1..size do
      task = evaluate(client, "before")
      respond("before")
      assert {:ok, _} = Task.await(task)
    end

    workers =
      if size == 1, do: [client], else: Enum.map(Supervisor.which_children(client), &elem(&1, 1))

    {client,
     Map.new(workers, fn worker -> {worker, Mint.HTTP.get_socket(:sys.get_state(worker).conn)} end)}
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
      "busy" ->
        for worker <- workers, do: :ok = :sys.change_code(worker, Client, "0.1.1", [])

      "response" ->
        # A response can be the first message after a plain module replacement.
        for {_, server, stream} <- active,
            do: send(server, {:respond, stream, TestServer.success()})
    end

    for worker <- workers, do: :ok = :sys.resume(worker)
    for {task, _, _} <- active, do: assert({:error, %{kind: :transport}} = Task.await(task))
    for _ <- queued, do: respond("queued")
    for task <- queued, do: assert({:ok, _} = Task.await(task))
  end

  defp load_release(build, scenario) do
    apps =
      if scenario == "client_only", do: ["typesafe_ai"], else: ~w(hpax mint telemetry typesafe_ai)

    modules =
      for app <- apps,
          file <- Path.wildcard(Path.join([build, app, "ebin", "*.beam"])) do
        {String.to_atom(Path.basename(file, ".beam")), String.to_charlist(file), File.read!(file)}
      end

    :ok = :code.atomic_load(modules)
  end
end
