defmodule TypeSafe.HotUpgradeTest do
  use ExUnit.Case, async: true

  alias TypeSafe.{Client, Connection, Error, PoolRegistry, Request, TestServer}

  defp start_client(size, handler) do
    owner = self()

    server =
      start_supervised!(
        {TestServer,
         handler: fn request ->
           send(owner, {:request, self(), request})
           handler.(request)
         end}
      )

    start_supervised!(
      {Client,
       api_key: "fixture",
       base_url: TestServer.url(server) <> "/proxy",
       model: "jev-1.13.0",
       pool_size: size}
    )
  end

  defp evaluate(client, opts \\ []) do
    defaults = [state: "sample", questions: %{"check" => TypeSafe.noul("?")}]
    TypeSafe.system_one(client, Keyword.merge(defaults, opts))
  end

  test "an operation failure on a compatible socket keeps its original exception" do
    client = start_client(1, fn _ -> {:reply, 200, TestServer.success(), []} end)
    assert {:ok, _} = evaluate(client)
    conn = :sys.get_state(client).conn

    assert_raise ArgumentError, "ordinary failure", fn ->
      Connection.run(conn, fn _ -> raise ArgumentError, "ordinary failure" end)
    end
  end

  # Leave only the original PID entry, as on a 0.1.1 worker at hot load.
  defp legacy_route(client) do
    [{owner, legacy}] = Registry.lookup(PoolRegistry, client)
    current = Tuple.insert_at(legacy, tuple_size(legacy), :custom)
    assert [{^owner, ^current}] = Registry.lookup(PoolRegistry, {:route, client})

    :sys.replace_state(owner, fn state ->
      Registry.unregister(PoolRegistry, {:route, client})
      state
    end)

    assert [] = Registry.lookup(PoolRegistry, {:route, client})
    {owner, legacy, current}
  end

  for size <- [1, 2] do
    @size size
    test "pool_size #{@size} upgrades the existing route and reuses the original connections" do
      client =
        start_client(@size, fn
          %{line: "GET " <> _} -> {:reply, 200, ~s({"models":[]}), []}
          _ -> {:reply, 200, TestServer.success(), []}
        end)

      sockets =
        for _ <- 1..@size do
          assert {:ok, _} = evaluate(client)
          assert_receive {:request, _, request}
          request.socket
        end

      {owner, legacy, current} = legacy_route(client)
      assert {:ok, _} = evaluate(client, long_context: true)
      assert_receive {:request, _, post}
      assert post.socket == hd(sockets)
      assert JSON.decode!(post.body)["model"] == "jev-1.13.0"
      assert post.headers["typesafe-danger-zone-long-context"] == "true"
      assert [{^owner, ^legacy}] = Registry.lookup(PoolRegistry, client)
      assert [{^owner, ^current}] = Registry.lookup(PoolRegistry, {:route, client})
      # Another first caller may already have read the same legacy entry.
      assert [{^owner, ^current}] = GenServer.call(owner, {:upgrade_route, client})

      assert {:ok, []} = TypeSafe.list_models(client)
      assert_receive {:request, _, get}
      assert get.socket == List.last(sockets)
      assert get.line == "GET /proxy/v1/models HTTP/1.1"
      refute Map.has_key?(get.headers, "typesafe-danger-zone-long-context")

      assert {:error, %Error{kind: :validation}} =
               evaluate(client,
                 assets: %{"sample" => TypeSafe.image("bytes", :png)},
                 questions: %{"check" => TypeSafe.box("Locate")}
               )

      refute_received {:request, _, _}
    end
  end

  test "a queued 0.1.1 JSON request keeps its original bytes and retry policy" do
    client =
      start_client(1, fn
        %{index: 1} ->
          receive do
            :release -> {:reply, 200, TestServer.success(), []}
          end

        %{index: 2} ->
          {:reply, 429, "{}", [{"retry-after", "0"}]}

        _ ->
          {:reply, 200, TestServer.success(), []}
      end)

    first = Task.async(fn -> evaluate(client) end)
    assert_receive {:request, server, _}, 2_000

    body =
      ~s({"state":"queued","questions":{"check":{"type":"noul","instructions":"?"}},"model":"pinned"})

    input = %{
      body: body,
      retry: %TypeSafe.Retry{max_attempts: 2},
      timeout: 5_000,
      started: System.monotonic_time(:millisecond)
    }

    pending = :gen_server.send_request(client, {:evaluate, input})
    assert map_size(:sys.get_state(client).requests) == 2
    send(server, :release)
    assert {:ok, _} = Task.await(first)
    assert {:reply, {:decode, _, _, _, 2}} = :gen_server.wait_response(pending, 5_000)

    for _ <- 1..2 do
      assert_receive {:request, ^server, post}
      assert post.line == "POST /proxy/v1/systemone HTTP/1.1"
      assert post.headers["content-type"] == "application/json"
      assert post.headers["content-length"] == to_string(byte_size(body))
      assert post.body == body
    end
  end

  test "a caller that prepared text before the upgrade can finish encoding" do
    {:ok, prepared} =
      Request.prepare(state: "queued", questions: %{"check" => TypeSafe.noul("?")})

    legacy = Map.drop(prepared, [:assets, :box, :headers])

    assert {:ok, encoded} = Request.encode_body(prepared, "pinned", :custom)
    assert Request.encode_body(legacy, "pinned", :custom) == {:ok, encoded}
    assert Request.encode_body(legacy, "pinned") == encoded
  end
end
