defmodule Ecdysis.Repl do
  @moduledoc """
  One REPL session: an OS process in its own process group (erlexec, as
  xipe_totec's `Sender.Direct`), monitored by the process that starts it.
  `:kill_group`: when the REPL ends -- killed, or dead by itself -- what it
  started goes with it (`:exec.kill/2` alone ends the REPL's own process
  and leaves its children running; checked 2026-12-08).
  Its output and its end come to that process as messages; the end is seen
  the moment it happens, with the signal when a signal ended it.

  It also runs in a systemd scope of its own when there is one
  (`Ecdysis.Scope`), ended with it -- killed, or dead by itself -- so a
  process that left its group ends too.
  """

  defstruct [:ospid, :pid, :n, :scope, bound: MapSet.new()]

  @sigkill 9

  @spec start(map(), pos_integer()) :: {:ok, %__MODULE__{}} | {:error, term()}
  def start(launch, n) do
    {:ok, _} = Application.ensure_all_started(:erlexec)
    scope = if Ecdysis.Scope.available?(), do: Ecdysis.Scope.new_name()
    argv = if scope, do: Ecdysis.Scope.wrap(launch["argv"], scope), else: launch["argv"]
    argv = Enum.map(argv, &String.to_charlist/1)
    env = Enum.map(launch["env"] || %{}, fn {k, v} -> {k, v} end)
    opts = [:stdin, :stdout, :stderr, :monitor, {:group, 0}, :kill_group, {:cd, String.to_charlist(launch["cwd"])}, {:env, env}]

    case :exec.run(argv, opts) do
      {:ok, pid, ospid} -> {:ok, %__MODULE__{ospid: ospid, pid: pid, n: n, scope: scope}}
      {:error, reason} -> {:error, {:spawn_failed, reason}}
    end
  end

  def write(%__MODULE__{ospid: ospid}, text), do: :exec.send(ospid, text)

  @doc "Kills the session's whole process group; waits for its end message."
  def kill(%__MODULE__{ospid: ospid, scope: scope}) do
    _ = :exec.kill(ospid, @sigkill)
    Ecdysis.Scope.stop(scope)

    receive do
      {:DOWN, ^ospid, :process, _, _} -> :ok
    after
      2_000 -> :ok
    end

    flush(ospid)
  end

  defp flush(ospid) do
    receive do
      {tag, ^ospid, _} when tag in [:stdout, :stderr] -> flush(ospid)
    after
      0 -> :ok
    end
  end

  @doc """
  Waits until `done?.(output so far)` says yes, the process ends, or the
  deadline (absolute, monotonic ms). `{:ok, value, output}`,
  `{:died, %{"status", "signal"}, output}` or `{:hung, output}`.
  """
  def await(%__MODULE__{ospid: ospid} = repl, done?, deadline, buffer \\ "") do
    case done?.(buffer) do
      {:ok, value} ->
        {:ok, value, buffer}

      :pending ->
        remaining = deadline - System.monotonic_time(:millisecond)

        receive do
          {tag, ^ospid, bin} when tag in [:stdout, :stderr] ->
            await(repl, done?, deadline, buffer <> bin)

          {:DOWN, ^ospid, :process, _, reason} ->
            # the REPL ended: what it left in its scope goes with it
            Ecdysis.Scope.stop(repl.scope)
            buffer = drain(ospid, buffer)

            case done?.(buffer) do
              {:ok, value} -> {:ok, value, buffer}
              :pending -> {:died, ending(reason), buffer}
            end
        after
          max(remaining, 0) -> {:hung, buffer}
        end
    end
  end

  defp drain(ospid, buffer) do
    receive do
      {tag, ^ospid, bin} when tag in [:stdout, :stderr] -> drain(ospid, buffer <> bin)
    after
      0 -> buffer
    end
  end

  @doc "How a process ended, as the record's `exit` says it."
  def ending(:normal), do: %{"status" => 0, "signal" => nil}

  def ending({:exit_status, raw}) do
    case :exec.status(raw) do
      {:status, code} -> %{"status" => code, "signal" => nil}
      {:signal, sig, _core} -> %{"status" => 128 + :exec.signal_to_int(sig), "signal" => signal_name(sig)}
    end
  end

  def ending(other), do: %{"status" => inspect(other), "signal" => nil}

  defp signal_name(sig) when is_atom(sig), do: sig |> Atom.to_string() |> String.upcase()
  defp signal_name(sig), do: "signal #{sig}"
end
