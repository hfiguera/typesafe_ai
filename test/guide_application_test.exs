defmodule TypeSafe.GuideApplicationTest do
  use ExUnit.Case, async: false

  alias TypeSafe.{Guide, TestServer}

  @tag :tmp_dir
  @tag timeout: 120_000
  test "the supervised inbox, telemetry and offline tests work together", %{tmp_dir: tmp} do
    server = start_supervised!({TestServer, handler: &Guide.handle_ticket/1})
    app = Path.join(tmp, "my_app")
    on_exit(fn -> File.rm_rf!(app) end)
    mix(tmp, ["new", "my_app", "--sup"])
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
    check_iex(app, ["-S", "mix"], Guide.example("getting-started", "MyApp.Inbox.classify"))
  end

  @tag :tmp_dir
  test "standalone IEx preserves the questions across the reference and concurrency guides", %{
    tmp_dir: tmp
  } do
    server = start_supervised!({TestServer, handler: &Guide.handle_ticket/1})
    [setup, _request] = Guide.blocks(File.read!("README.md"))
    [_, start] = String.split(setup, "\n\n", parts: 2)

    # Load the compiled checkout instead of fetching packages with Mix.install/1.
    assert start =~ "api_key: System.fetch_env!"

    start =
      String.replace(start, "api_key:", "base_url: #{inspect(TestServer.url(server))}, api_key:")

    check_iex(tmp, ["-pa", Path.join(Mix.Project.build_path(), "lib/*/ebin")], """
    {:ok, _} = Application.ensure_all_started(:typesafe_ai)
    #{start}
    """)
  end

  defp check_iex(dir, args, setup) do
    [_setup, quick_start] = Guide.blocks(File.read!("README.md"))
    [team, urgency, refund, submit, details, _structured] = Guide.examples("questions")
    [simulate_error, _handle_error] = Guide.module_examples(TypeSafe.Error)

    commands = [
      setup,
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
      "[ok: 0.99, ok: 0.01] = results",
      ~s|IO.puts("Guide session complete")|,
      "System.halt(0)"
    ]

    # IEx parses stdin one line at a time. v() must follow the example without a blank line.
    input = Enum.map_join(commands, "\n", &String.trim/1)
    file = Path.join(dir, "guide.iex")
    File.write!(file, input <> "\n")
    on_exit(fn -> File.rm(file) end)
    command = ~S(exec iex --dot-iex /dev/null "$@" < guide.iex)
    log = run(dir, "sh", ["-c", command, "iex" | args], "dev")
    # IEx continues reading after exceptions and can still exit successfully.
    refute log =~ "** (", log
    assert log =~ "Guide session complete", log
  end

  defp configure(app, url) do
    # Keep the documented requirement, but test this checkout with the locked dependencies.
    deps = Guide.example("getting-started", "defp deps")
    local = String.replace(deps, "}]", ", path: #{inspect(File.cwd!())}}]")
    replace(app, "mix.exs", ~r/  defp deps do.*?\n  end/s, local)
    File.cp!("mix.lock", Path.join(app, "mix.lock"))

    runtime = Guide.example("getting-started", "import Config")
    assert runtime =~ "api_key: System.fetch_env!"
    runtime = String.replace(runtime, "api_key:", "base_url: #{inspect(url)}, api_key:")
    File.mkdir_p!(Path.join(app, "config"))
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
    run(dir, "mix", args, env)
  end

  defp run(dir, executable, args, env) do
    vars = [
      {"MIX_ENV", env},
      {"MIX_DEPS_PATH", Mix.Project.deps_path()},
      {"MIX_BUILD_ROOT", nil},
      {"MIX_BUILD_PATH", nil},
      {"HEX_OFFLINE", "1"},
      {"TYPESAFE_API_KEY", if(env == "dev", do: "fixture")}
    ]

    {output, status} = System.cmd(executable, args, cd: dir, env: vars, stderr_to_stdout: true)
    assert status == 0, output
    output
  end
end
