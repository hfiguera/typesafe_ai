defmodule TypeSafe.MixProject do
  use Mix.Project

  @source_url "https://github.com/hfiguera/typesafe_ai"
  @version "0.2.0"

  def project do
    [
      app: :typesafe_ai,
      version: @version,
      elixir: "~> 1.18",
      start_permanent: Mix.env() == :prod,
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      aliases: [
        quality: [
          "format --check-formatted",
          "compile --warnings-as-errors",
          "credo --strict",
          "ex_dna",
          "credence",
          "dialyzer"
        ]
      ],
      description:
        "An Elixir client for TypeSafe AI with typed responses and bounded concurrency",
      source_url: @source_url,
      package: [
        licenses: ["MIT"],
        files: ["lib", "guides", "mix.exs", "README.md", "CHANGELOG.md", "LICENSE", "DESIGN.md"],
        links: %{
          "GitHub" => @source_url,
          "Changelog" => @source_url <> "/blob/v#{@version}/CHANGELOG.md",
          "TypeSafe API" => "https://docs.typesafe.ai/api"
        }
      ],
      docs: docs(),
      dialyzer: [
        plt_local_path: "priv/plts",
        plt_core_path: "priv/plts",
        plt_add_apps: [:mix, :credence]
      ]
    ]
  end

  def application,
    do: [
      mod: {TypeSafe.Application, []},
      extra_applications: [:logger, :crypto, :ssl, :public_key, :inets]
    ]

  defp docs do
    [
      main: "readme",
      filter_modules: ~r/^Elixir\.TypeSafe(?:\.|$)/,
      # Markdown exports retain relative source links instead of rewriting them.
      assets: %{"guides" => "guides", "guides/assets" => "assets"},
      extras: [
        {"README.md", title: "Overview and quick start"},
        "guides/getting-started.md",
        "guides/testing.md",
        "guides/questions.md",
        "guides/responses.md",
        "guides/models-and-images.md",
        "guides/examples.md",
        "guides/errors-and-retries.md",
        "guides/configuration.md",
        "guides/telemetry.md",
        "guides/performance.md",
        "guides/hot-upgrades.md",
        "CHANGELOG.md",
        {"LICENSE", title: "License"}
      ],
      groups_for_extras: [
        "Start here": ["README.md", "guides/getting-started.md", "guides/testing.md"],
        "Using TypeSafe": [
          "guides/questions.md",
          "guides/responses.md",
          "guides/models-and-images.md",
          "guides/examples.md"
        ],
        "Run in production": ~r/guides\//,
        Releases: ["CHANGELOG.md", "LICENSE"]
      ],
      groups_for_modules: [
        "Client API": [TypeSafe, TypeSafe.Client, TypeSafe.Question, TypeSafe.Image],
        Results: [
          TypeSafe.Response,
          TypeSafe.Model,
          TypeSafe.Answer.Box,
          TypeSafe.Answer.Choice,
          TypeSafe.Answer.Score,
          TypeSafe.Answer.Noul
        ],
        "Errors and retries": [TypeSafe.Error, TypeSafe.Retry],
        "Hot upgrades": [TypeSafe.Upgrade]
      ]
    ] ++ docs_links(@version)
  end

  # The 0.2.0 archive predates the new guides. ExDoc's default footer links
  # to individual files in that archive, even for docs-only updates.
  defp docs_links("0.2.0") do
    [
      source_ref: "main",
      footer: false,
      before_closing_footer_tag: %{
        html: """
        <p class="line">
          <a href="https://hex.pm/packages/typesafe_ai/0.2.0">Hex Package</a>
          <a href="https://preview.hex.pm/preview/typesafe_ai/0.2.0">Hex Preview</a>
          <button class="a-main footer-button display-quick-switch">Go to package docs</button>
          <a href="llms.txt">View llms.txt</a>
          <a href="typesafe_ai.epub">Download ePub</a>
        </p>
        """
      }
    ]
  end

  defp docs_links(version), do: [source_ref: "v#{version}"]

  defp elixirc_paths(:test), do: ["lib", "dev", "test/support"]
  defp elixirc_paths(:dev), do: ["lib", "dev"]
  defp elixirc_paths(_env), do: ["lib"]

  defp deps do
    [
      {:mint, "~> 1.10"},
      {:telemetry, "~> 1.3"},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:ex_slop, "~> 0.4.4", only: [:dev, :test], runtime: false},
      {:ex_dna, "~> 1.5", only: [:dev, :test], runtime: false},
      {:credence, "~> 0.8.1", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:ex_doc, "~> 0.40", only: :dev, runtime: false}
    ]
  end
end
