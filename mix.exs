defmodule Ecdysis.MixProject do
  use Mix.Project

  # No Hex dependencies: erlexec comes from the flake (on ERL_LIBS), as in
  # xipe_totec.
  def project do
    [
      app: :ecdysis,
      version: "0.1.0",
      elixir: "~> 1.18",
      start_permanent: false,
      deps: [],
      escript: [main_module: Ecdysis.CLI, name: "ecdysis"]
    ]
  end

  def application, do: [extra_applications: [:logger]]
end
