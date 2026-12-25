defmodule TypeSafe.GuideApplicationTest do
  use ExUnit.Case, async: false

  alias TypeSafe.{Guide, TestServer}

  @tag :tmp_dir
  @tag timeout: 120_000
  test "the supervised inbox, telemetry and offline tests work together", %{tmp_dir: tmp} do
    server = start_supervised!({TestServer, handler: fn _ -> Guide.reply(Guide.ticket()) end})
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
    vars = [
      {"MIX_ENV", env},
      {"MIX_DEPS_PATH", Mix.Project.deps_path()},
      {"MIX_BUILD_ROOT", nil},
      {"MIX_BUILD_PATH", nil},
      {"HEX_OFFLINE", "1"},
      {"TYPESAFE_API_KEY", if(env == "dev", do: "fixture")}
    ]

    {output, status} = System.cmd("mix", args, cd: dir, env: vars, stderr_to_stdout: true)
    assert status == 0, output
    output
  end
end
