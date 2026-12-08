defmodule Ecdysis.Scope do
  @moduledoc """
  A REPL's own cgroup: a transient systemd scope of the user's instance
  (`systemd-run --user --scope`), ended with the REPL, so whatever the REPL
  started ends too -- also a process that left its process group
  (`setsid`, a daemon, a cleared environment), which `:kill_group` does not
  reach. The same rule as Xipe Totec's (D-repl-scope,
  `lib/repl/scope.exs`), written again here: ecdysis does not depend on
  Xipe Totec.

  `systemd-run --scope` executes the command in place: the REPL keeps the
  pid erlexec started, its environment and directory, and its death (the
  signal) is seen as before. Used when `systemd-run` is found and a probe
  scope starts (once per BEAM); otherwise, or with `ECDYSIS_SCOPE=off`, the
  REPL runs in its process group only.
  """

  @key {__MODULE__, :available}

  @spec available?() :: boolean()
  def available? do
    if System.get_env("ECDYSIS_SCOPE") == "off" do
      false
    else
      case :persistent_term.get(@key, :unknown) do
        :unknown ->
          result = probe()
          :persistent_term.put(@key, result)
          result

        known ->
          known
      end
    end
  end

  defp probe do
    with run when is_binary(run) <- System.find_executable("systemd-run"),
         true <- is_binary(System.find_executable("systemctl")),
         t when is_binary(t) <- System.find_executable("true") do
      {_, status} = System.cmd(run, prefix(run, new_name()) ++ [t], stderr_to_stdout: true)
      status == 0
    else
      _ -> false
    end
  rescue
    _ -> false
  end

  @spec new_name() :: String.t()
  def new_name, do: "ecdysis-#{System.pid()}-#{System.unique_integer([:positive])}.scope"

  @doc """
  `argv` started inside the scope `name`. `--expand-environment=no`:
  systemd-run would otherwise read `$NAME` and `$$` in the command as its
  own, and an argument would not reach the REPL as written.
  """
  @spec wrap([String.t()], String.t()) :: [String.t()]
  def wrap(argv, name), do: prefix(System.find_executable("systemd-run"), name) ++ argv

  defp prefix(run, name),
    do: [run, "--user", "--scope", "--quiet", "--collect", "--expand-environment=no", "--unit=" <> name, "--"]

  @doc "Ends every process in the scope (SIGKILL). A scope already gone is fine."
  @spec stop(String.t() | nil) :: :ok
  def stop(nil), do: :ok

  def stop(name) do
    System.cmd("systemctl", ["--user", "kill", "--signal=KILL", name], stderr_to_stdout: true)
    :ok
  end
end
