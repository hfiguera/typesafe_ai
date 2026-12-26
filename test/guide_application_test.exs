defmodule TypeSafe.GuideApplicationTest do
  use ExUnit.Case, async: false

  alias TypeSafe.{Guide, TestServer}

  test "the shell check distinguishes missing, empty and exported keys without printing them" do
    [check] =
      File.read!("guides/getting-started.md")
      |> Guide.blocks("sh")
      |> Enum.filter(&String.starts_with?(&1, "elixir -e"))

    for {key, expected} <- [
          {nil, "Key is missing"},
          {"", "Key is empty"},
          {"private-test-value", "Key is set"}
        ] do
      assert {output, 0} = run(File.cwd!(), "sh", ["-c", check], "dev", key)
      assert String.trim(output) == expected
    end
  end

  @tag :tmp_dir
  @tag timeout: 120_000
  test "the supervised inbox, telemetry and offline tests work together", %{tmp_dir: tmp} do
    server = start_supervised!({TestServer, handler: &Guide.handle_ticket/1})
    app = new_app(tmp)
    configure(app, TestServer.url(server))

    inbox = Guide.example("getting-started", "defmodule MyApp.Inbox")
    file = Path.join(app, "lib/my_app/inbox.ex")
    File.write!(file, inbox)
    check_request(app)

    testable = Guide.example("testing", "defmodule MyApp.Inbox do")
    assert apply_edits(inbox) == testable
    File.write!(file, testable)

    File.write!(
      Path.join(app, "test/inbox_test.exs"),
      Guide.example("testing", "defmodule MyApp.InboxTest")
    )

    mix(app, ["test", "test/inbox_test.exs"])
    check_request(app)

    check_sessions(app, "Mix application", "")
  end

  @tag :tmp_dir
  @tag timeout: 120_000
  test "pooling and a custom CA work together for the getting started client", %{tmp_dir: tmp} do
    check_pools(tmp, "getting-started", "typesafe_children =", [{MyApp.TypeSafe, "fixture"}])
  end

  @tag :tmp_dir
  @tag timeout: 120_000
  test "two clients share pooling and TLS settings but keep separate keys", %{tmp_dir: tmp} do
    check_pools(tmp, "configuration", "names =", [
      {MyApp.TypeSafe, "fixture"},
      {MyApp.SecondaryTypeSafe, "secondary-fixture"}
    ])
  end

  test "the two-key shell check reports missing, empty and set values without showing them" do
    [secondary, check] = Guide.blocks(File.read!("guides/configuration.md"), "sh")

    [primary] =
      File.read!("guides/getting-started.md")
      |> Guide.blocks("sh")
      |> Enum.filter(&String.starts_with?(&1, "printf"))

    for {input, first, second} <- [
          {"", "missing", "missing"},
          {primary, "set", "missing"},
          {secondary, "missing", "set"},
          {primary <> secondary, "set", "empty"},
          {secondary <> primary, "empty", "set"}
        ] do
      script = """
      {
      #{input}
      #{check}
      } <<'EOF'
      private-test-value

      EOF
      """

      assert {output, 0} = run(File.cwd!(), "bash", ["-c", script], "dev", nil)

      assert String.ends_with?(
               output,
               "TYPESAFE_API_KEY is #{first}\nSECONDARY_TYPESAFE_API_KEY is #{second}\n"
             )

      refute output =~ "private-test-value"
    end
  end

  @tag :tmp_dir
  @tag timeout: 120_000
  test "Mix IEx identifies a rejected key and verifies each replacement independently", %{
    tmp_dir: tmp
  } do
    app = new_app(tmp)
    owner = self()

    handler = fn %{line: "GET /v1/models " <> _, headers: %{"authorization" => auth}} ->
      send(owner, {:lookup, auth})

      case auth do
        "Bearer rejected" -> {:reply, 401, "", []}
        _ -> {:reply, 200, ~s({"models":[]}), []}
      end
    end

    server = start_supervised!({TestServer, handler: handler})
    configure_clients(app, "configuration", "names =", server, [])
    check_missing_keys(app)
    lookup = Guide.example("configuration", "check_key =")
    rejected = {:error, :http, 401}

    for {keys, expected} <- [
          {{"primary-old", "rejected"}, [primary: :ok, secondary: rejected]},
          {{"primary-old", "secondary-new"}, [primary: :ok, secondary: :ok]},
          {{"rejected", "secondary-new"}, [primary: rejected, secondary: :ok]},
          {{"primary-new", "secondary-new"}, [primary: :ok, secondary: :ok]}
        ] do
      log = check_iex(app, ["-S", "mix"], keys, [lookup, "#{inspect(expected)} = v()"])
      {primary, secondary} = keys
      refute log =~ primary
      refute log =~ secondary
      assert_received {:lookup, "Bearer " <> ^primary}
      assert_received {:lookup, "Bearer " <> ^secondary}
      refute_received {:lookup, _}
    end
  end

  defp check_missing_keys(app) do
    for {keys, reason} <- [
          {{nil, "secondary-valid"}, "environment variable \"TYPESAFE_API_KEY\""},
          {{"primary-valid", nil}, "environment variable \"SECONDARY_TYPESAFE_API_KEY\""},
          {{"", "secondary-valid"}, ":configuration"},
          {{"primary-valid", ""}, ":configuration"}
        ] do
      {log, status} = iex(app, ["-S", "mix"], [], keys)
      assert status != 0, log
      assert log =~ reason, log
      refute_received {:lookup, _}
    end
  end

  @tag :tmp_dir
  test "standalone IEx preserves the questions across the reference and concurrency guides", %{
    tmp_dir: tmp
  } do
    server = start_supervised!({TestServer, handler: &Guide.handle_ticket/1})
    [setup, _request] = Guide.blocks(File.read!("README.md"))
    assert setup == Guide.example("getting-started", "Mix.install")
    [_, start] = String.split(setup, "\n\n", parts: 2)

    # Load the compiled checkout instead of fetching packages with Mix.install/1.
    assert start =~ "api_key: System.fetch_env!"

    start =
      String.replace(start, "api_key:", "base_url: #{inspect(TestServer.url(server))}, api_key:")

    check_sessions(tmp, "Standalone IEx", """
    {:ok, _} = Application.ensure_all_started(:typesafe_ai)
    #{start}
    """)
  end

  defp check_sessions(dir, mode, setup) do
    # Use the restart command from the matching bullet, including its Mix flags.
    guide = File.read!("guides/getting-started.md")
    [_, restart] = String.split(guide, "### Restart after changing the key")
    [_, command] = Regex.run(~r/\*\*#{mode}\*\*[^`]*`([^`]+)`/, restart)
    ["iex" | flags] = OptionParser.split(command)

    [_setup, quick_start] = Guide.blocks(File.read!("README.md"))

    {args, request, rejected, accepted} =
      case mode do
        "Standalone IEx" ->
          path = Path.join(Mix.Project.build_path(), "lib/*/ebin")
          {["-pa", path | flags], quick_start, "{:error, :http, 401}", ~s|{"billing", 0.99}|}

        "Mix application" ->
          inbox = Guide.example("getting-started", "MyApp.Inbox.classify")

          {flags, inbox, "{:error, %TypeSafe.Error{kind: :http, status: 401}}",
           ~s|{:ok, %{team: "billing"}}|}
      end

    {missing, _} = iex(dir, args, [setup], nil)
    assert missing =~ "System.EnvError"
    assert missing =~ "TYPESAFE_API_KEY"

    {empty, status} = iex(dir, args, [setup], "")
    assert empty =~ ":configuration", empty

    if mode == "Standalone IEx" do
      assert empty =~ "MatchError"
    else
      assert status != 0
      assert empty =~ "failed to start child: TypeSafe.Client"
    end

    lookup = Guide.example("getting-started", "TypeSafe.list_models")

    check_iex(dir, args, "rejected-fixture", [
      setup,
      request,
      "#{rejected} = v()",
      lookup,
      "{:error, %TypeSafe.Error{kind: :http, status: 401}} = v()"
    ])

    # Start a fresh VM with the replacement key, then continue across the guides.
    check_iex(dir, args, "fixture", [
      setup,
      lookup,
      "{:ok, [%TypeSafe.Model{}]} = v()",
      request,
      "#{accepted} = v()"
      | guide_commands(quick_start)
    ])
  end

  defp guide_commands(quick_start) do
    [team, urgency, refund, submit, details, _structured] = Guide.examples("questions")
    [simulate_error, _handle_error] = Guide.module_examples(TypeSafe.Error)

    [
      Guide.module_example(TypeSafe.Answer.Score),
      ~s|{"Today", 0.4} = v()|,
      quick_start,
      details,
      ~s|{:available_questions, ["refund", "team"]} = v()|,
      Guide.module_example(TypeSafe),
      details,
      ~s|{:available_questions, ["refund"]} = v()|,
      simulate_error,
      details,
      "{:error, :http, 401} = v()",
      team,
      urgency,
      refund,
      submit,
      ~s|{"billing", 1.4, 0.98} = v()|,
      Guide.example("responses", "result ="),
      Guide.module_example(TypeSafe.Response),
      "%TypeSafe.Question{} = team",
      Guide.module_example(TypeSafe.Answer.Choice),
      ~s|{"billing", 1.0} = {selected_team, selected_probability}|,
      submit,
      ~s|{"billing", 1.4, 0.98} = v()|,
      details,
      "%{team_probability: 0.8, middle_probability: 0.4} = v()",
      Guide.example("configuration", "questions ="),
      "[ok: 0.99, ok: 0.01] = results"
    ]
  end

  defp check_iex(dir, args, key, commands) do
    {log, status} = iex(dir, args, commands, key)
    assert status == 0, log
    # IEx continues reading after exceptions and can still exit successfully.
    refute log =~ "** (", log
    assert log =~ "Guide session complete", log

    log
  end

  defp iex(dir, args, commands, key) do
    # IEx parses stdin one line at a time. v() must follow the example without a blank line.
    input = Enum.map_join(commands, "\n", &String.trim/1)
    file = Path.join(dir, "guide.iex")
    File.write!(file, input <> "\nIO.puts(\"Guide session complete\")\nSystem.halt(0)\n")
    on_exit(:remove_input, fn -> File.rm(file) end)
    command = ~S(exec iex --dot-iex /dev/null "$@" < guide.iex)
    run(dir, "sh", ["-c", command, "iex" | args], "dev", key)
  end

  defp new_app(tmp) do
    app = Path.join(tmp, "my_app")
    on_exit(fn -> File.rm_rf!(app) end)
    mix(tmp, ["new", "my_app", "--sup"])

    # Keep the documented requirement, but test this checkout with the locked dependencies.
    deps = Guide.example("getting-started", "defp deps")
    local = String.replace(deps, "}]", ", path: #{inspect(File.cwd!())}}]")
    replace(app, "mix.exs", ~r/  defp deps do.*?\n  end/s, local)
    File.cp!("mix.lock", Path.join(app, "mix.lock"))
    File.mkdir_p!(Path.join(app, "config"))
    app
  end

  defp configure_clients(app, guide, prefix, server, settings) do
    runtime = Guide.example(guide, "import Config")
    children = Guide.example(guide, prefix)
    replace(app, "lib/my_app/application.ex", ~r/    children = \[.*?\n    \]/s, children)

    endpoint = "config :my_app, :typesafe, base_url: #{inspect(TestServer.url(server))}"
    settings = Enum.join(settings ++ [endpoint, "end"], "\n")

    File.write!(
      Path.join(app, "config/runtime.exs"),
      String.replace(runtime, ~r/^end$/m, settings)
    )
  end

  defp check_pools(tmp, guide, prefix, clients) do
    app = new_app(tmp)
    server = https_server()
    # Append the three guide examples inside the existing else branch, in reading order.
    defaults = Guide.example("configuration", "config :my_app, :typesafe, model:")
    pool = Guide.example("configuration", "config :my_app, :typesafe, pool_size:")
    tls = Guide.example("configuration", "config :my_app, :typesafe, transport_opts:")
    ca = Path.expand("fixtures/ca.pem", __DIR__)
    tls = String.replace(tls, "/etc/my_app/typesafe-ca.pem", ca)
    configure_clients(app, guide, prefix, server, [defaults, pool, tls])

    mix(app, [
      "run",
      "-e",
      """
      nil = Process.whereis(MyApp.TypeSafe)
      nil = Process.whereis(MyApp.SecondaryTypeSafe)
      """
    ])

    script = """
    for client <- #{inspect(Keyword.keys(clients))} do
      %{active: 4} = Supervisor.count_children(client)
      for _ <- 1..4, do: {:ok, []} = TypeSafe.list_models(client)
    end
    """

    mix(app, ["run", "-e", script], "dev")

    for {_client, key} <- clients do
      connections =
        for _ <- 1..4, into: MapSet.new() do
          assert_received {:https, authorization, connection}
          assert authorization == "Bearer " <> key
          connection
        end

      assert MapSet.size(connections) == 4
    end
  end

  defp https_server do
    owner = self()

    handler = fn request ->
      send(owner, {:https, request.headers["authorization"], self()})
      {:reply, 200, ~s({"models":[]}), []}
    end

    options = [
      certfile: Path.expand("fixtures/server-cert.pem", __DIR__),
      keyfile: Path.expand("fixtures/server-key.pem", __DIR__)
    ]

    start_supervised!({TestServer, handler: handler, transport: :ssl, socket_options: options})
  end

  defp configure(app, url) do
    runtime = Guide.example("getting-started", "import Config")
    assert runtime =~ "api_key: System.fetch_env!"
    runtime = String.replace(runtime, "api_key:", "base_url: #{inspect(url)}, api_key:")
    File.write!(Path.join(app, "config/runtime.exs"), runtime)
    File.write!(Path.join(app, "config/config.exs"), Guide.example("telemetry", "import Config"))

    File.write!(
      Path.join(app, "lib/my_app/type_safe_telemetry.ex"),
      Guide.example("telemetry", "defmodule")
    )

    attach = Guide.example("telemetry", ":ok = MyApp")
    children = Guide.example("getting-started", "typesafe_children =")

    replace(
      app,
      "lib/my_app/application.ex",
      ~r/    children = \[.*?\n    \]/s,
      attach <> "\n" <> children
    )

    stop = Guide.example("telemetry", "@impl true")
    replace(app, "lib/my_app/application.ex", ~r/^end$/m, stop <> "end")
  end

  defp replace(app, file, pattern, snippet) do
    path = Path.join(app, file)
    source = File.read!(path)
    assert source =~ pattern
    File.write!(path, String.replace(source, pattern, fn _ -> snippet end))
  end

  defp apply_edits(inbox) do
    edits = Regex.scan(~r/Replace `([^`]+)` with\s+`([^`]+)`/, File.read!("guides/testing.md"))
    assert [_, _] = edits
    Enum.reduce(edits, inbox, fn [_, old, new], source -> String.replace(source, old, new) end)
  end

  defp check_request(app) do
    call = Guide.example("getting-started", "MyApp.Inbox.classify")
    expected = Guide.example("getting-started", "{:ok, %{team:")
    restart = Guide.example("telemetry", ":ok = Application.stop")

    script = """
    true = (#{call}) == (#{expected})
    Logger.flush()
    #{restart}
    IO.puts("Inbox restarted")
    true = (#{call}) == (#{expected})
    Logger.flush()
    attached? = fn ->
      handlers = :telemetry.list_handlers([:typesafe, :request, :stop])
      Enum.any?(handlers, &(&1.id == MyApp.TypeSafeTelemetry))
    end
    true = attached?.()
    :ok = Application.stop(:my_app)
    false = attached?.()
    """

    log = mix(app, ["run", "-e", script], "dev")

    [sample] = Guide.blocks(File.read!("guides/telemetry.md"), "text")
    [before_restart, after_restart] = String.split(log, "Inbox restarted")

    for output <- [before_restart, after_restart] do
      lines =
        String.split(output, "\n")
        |> Enum.filter(&String.contains?(&1, "TypeSafe request finished"))

      assert Enum.map(lines, &normalize_duration/1) == [normalize_duration(String.trim(sample))]
    end
  end

  defp normalize_duration(text) do
    String.replace(text, ~r/duration_ms=\d+/, "duration_ms=<elapsed>")
  end

  defp mix(dir, args, env \\ "test") do
    {output, status} = run(dir, "mix", args, env, if(env == "dev", do: "fixture"))
    assert status == 0, output
    output
  end

  defp run(dir, executable, args, env, key) when is_binary(key) or is_nil(key) do
    run(dir, executable, args, env, {key, if(key, do: "secondary-fixture")})
  end

  defp run(dir, executable, args, env, {primary, secondary}) do
    vars = [
      {"MIX_ENV", env},
      {"MIX_DEPS_PATH", Mix.Project.deps_path()},
      {"MIX_BUILD_ROOT", nil},
      {"MIX_BUILD_PATH", nil},
      {"HEX_OFFLINE", "1"},
      {"TYPESAFE_API_KEY", primary},
      {"SECONDARY_TYPESAFE_API_KEY", secondary}
    ]

    # System.cmd/3 can unset an empty environment value. Set it in the child instead.
    empty = for {name, ""} <- vars, do: name <> "="
    System.cmd("env", empty ++ [executable | args], cd: dir, env: vars, stderr_to_stdout: true)
  end
end
