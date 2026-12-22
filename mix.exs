defmodule ExJSON.MixProject do
  use Mix.Project

  @version "2.0.2"
  @source_url "https://github.com/cblage/elixir-json"

  def project do
    [
      app: :json,
      version: @version,
      elixir: "~> 1.15",
      elixirc_paths: elixirc_paths(Mix.env()),
      deps: deps(),
      description:
        "Fast, RFC 8259 and ECMA-404 compliant JSON encoder and decoder in pure Elixir",
      package: package(),
      source_url: @source_url,
      homepage_url: "https://hex.pm/packages/json",
      test_coverage: [tool: ExCoveralls],
      docs: docs(),
      dialyzer: [
        ignore_warnings: "dialyzer.ignore",
        plt_add_apps: [:decimal]
      ]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  def cli do
    [
      preferred_envs: [
        coveralls: :test,
        "coveralls.detail": :test,
        "coveralls.post": :test,
        "coveralls.html": :test,
        "coveralls.json": :test
      ]
    ]
  end

  def application do
    [
      extra_applications: [:logger]
    ]
  end

  defp deps do
    [
      {:decimal, "~> 1.0 or ~> 2.0 or ~> 3.0", optional: true},
      {:benchee, "~> 1.5", only: :dev},
      {:jason, "~> 1.4", only: [:dev, :test]},
      {:ex_doc, "~> 0.40", only: :dev, runtime: false},
      {:credo, "~> 1.7", only: [:dev, :test], runtime: false},
      {:dialyxir, "~> 1.4", only: [:dev, :test], runtime: false},
      {:excoveralls, "~> 0.18", only: :test, runtime: false}
    ]
  end

  defp docs do
    [
      main: "readme",
      name: "ExJSON",
      source_ref: "v#{@version}",
      canonical: "https://hexdocs.pm/json",
      source_url: @source_url,
      extras: [
        "README.md",
        "guides/migrating_from_jason.md",
        "guides/migrating_from_stdlib_json.md",
        "guides/streaming_and_security.md",
        "CHANGELOG.md",
        "LICENSE"
      ],
      groups_for_extras: [
        Guides: ~r/guides\/.*/
      ],
      groups_for_modules: [
        "Core API": [
          ExJSON,
          ExJSON.Stream,
          ExJSON.Formatter,
          ExJSON.Fragment,
          ExJSON.OrderedObject,
          ExJSON.Helpers,
          ExJSON.Sigil
        ],
        Protocols: [
          ExJSON.Encoder,
          ExJSON.Decoder
        ],
        Exceptions: [
          ExJSON.Encoder.Error,
          ExJSON.Decoder.Error,
          ExJSON.Decoder.UnexpectedTokenError,
          ExJSON.Decoder.UnexpectedEndOfBufferError
        ],
        "Low-Level Parsers and Utilities": [
          ExJSON.Parser,
          ExJSON.Parser.Array,
          ExJSON.Parser.Number,
          ExJSON.Parser.Object,
          ExJSON.Parser.String,
          ExJSON.Parser.Unicode,
          ExJSON.Encoder.Helpers,
          ExJSON.Logger
        ]
      ]
    ]
  end

  defp package do
    [
      files: ~w(lib guides mix.exs README.md CHANGELOG.md LICENSE),
      maintainers: ["cblage"],
      licenses: ["BSD-3-Clause"],
      links: %{"GitHub" => @source_url}
    ]
  end
end
