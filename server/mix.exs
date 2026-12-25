defmodule Alexandria.MixProject do
  use Mix.Project

  def project do
    [
      app: :alexandria,
      version: "0.1.0",
      elixir: "~> 1.18",
      elixirc_paths: elixirc_paths(Mix.env()),
      start_permanent: Mix.env() == :prod,
      aliases: aliases(),
      deps: deps(),
      package: [licenses: ["Apache-2.0"]]
    ]
  end

  def application do
    [
      mod: {Alexandria.Application, []},
      extra_applications: [:logger, :runtime_tools, :xmerl, :crypto]
    ]
  end

  defp elixirc_paths(:test), do: ["lib", "test/support"]
  defp elixirc_paths(_), do: ["lib"]

  defp deps do
    [
      {:phoenix, "~> 1.7.18"},
      {:phoenix_ecto, "~> 4.6"},
      {:ecto_sql, "~> 3.12"},
      {:postgrex, "~> 0.19"},
      {:phoenix_html, "~> 4.1"},
      {:phoenix_live_view, "~> 1.0"},
      {:phoenix_live_reload, "~> 1.5", only: :dev},
      {:bandit, "~> 1.6"},
      {:jason, "~> 1.4"},
      {:plug, "~> 1.16"},
      {:pbkdf2_elixir, "~> 2.2"},
      {:assent, "~> 0.3"},
      {:anubis_mcp, "~> 2.2"},
      {:y_ex, "~> 0.15.0"},
      {:mdex, "~> 0.15"},
      {:yaml_elixir, "~> 2.13"},
      {:req_llm, "~> 1.33"},
      {:hammer, "~> 7.6"},
      {:lazy_html, "~> 0.1.0", only: :test}
    ]
  end

  defp aliases do
    [
      setup: ["deps.get", "ecto.setup"],
      "ecto.setup": ["ecto.create", "ecto.migrate"],
      "ecto.reset": ["ecto.drop", "ecto.setup"],
      "test.db": ["ecto.create --quiet", "ecto.migrate --quiet", "test"]
    ]
  end
end
