defmodule Ecdysis.Run do
  @moduledoc """
  Evaluates a recorded pass again, taking it for granted that the REPL may
  die.

  Every row the record planned (`entry`) gets one line out, in the order of
  the plan:

  - a row the record has a result for is taken from it (`source`
    `"record"`); the row the REPL died on becomes `died`, with the signal
  - a row Xipe Totec never evaluated (`aborted`: the REPL had died) is
    evaluated here (`source` `"ecdysis"`): a REPL is started as the
    record's `launch` says and the row's recorded `code` is written. A row
    referring to a row whose session variable (`xt_<id>`) is not in this
    session has that row's code written first again (the functions are
    taken as referentially transparent, as Xipe Totec does)
  - when the REPL dies, the row is `died` and a new REPL is started for the
    next row; when it hangs past the row's deadline, it is killed, the row
    is `session_hung`, and the same. After `max_restarts` such restarts the
    rows left are `not_evaluated` (`max_restarts`); a REPL that does not
    start makes them so at once (`boot_failed`), without counting: it is
    not tried again row by row

  Rows Xipe Totec left out before the pass (`skipped`, no `entry`) come
  after, from the record.

  The REPL is an OS process this process monitors: its death arrives as a
  message the moment it happens. The restart is not a supervisor's (which
  would start the same work again): the row it died on is not tried again.
  """

  alias Ecdysis.{Markers, Record, Repl}

  @defaults [max_restarts: 3, deadline_padding_ms: 2_000, boot_timeout_ms: 15_000, exit_wait_ms: 2_000, output_bytes: 4_096]

  @spec run(Record.t(), keyword()) :: [map()]
  def run(%Record{} = rec, opts \\ []) do
    opts = Keyword.merge(@defaults, opts)
    st = %{rec: rec, opts: opts, repl: nil, n: 0, restarts: 0, broken: nil, out: %{}}

    st = Enum.reduce(rec.entries, st, &row/2)
    if st.repl, do: close(st.repl, rec.launch, opts)

    planned = MapSet.new(rec.entries, & &1["call"])
    left_out = for {id, r} <- rec.results, not MapSet.member?(planned, id), do: from_record(id, r)
    Enum.map(rec.entries, &st.out[&1["call"]]) ++ Enum.sort_by(left_out, & &1["id"])
  end

  defp row(%{"call" => id} = entry, st) do
    r = st.rec.results[id]

    cond do
      st.rec.died && st.rec.died.call == id -> put(st, id, died(id, "record", st.rec.died, st.rec.died.output, st.opts))
      r == nil or r["outcome"] == "aborted" -> evaluate(entry, st)
      true -> put(st, id, from_record(id, r))
    end
  end

  defp put(st, id, line), do: %{st | out: Map.put(st.out, id, line)}

  # ---- evaluating one row ---------------------------------------------------

  defp evaluate(%{"call" => id} = entry, st) do
    cond do
      st.broken -> put(st, id, not_evaluated(id, st.broken))
      true ->
        case session(st) do
          {:ok, st} -> with_refs(entry, st)
          {:error, st} -> put(st, id, not_evaluated(id, st.broken))
        end
    end
  end

  # the rows it refers to whose variables this session lacks: written first again
  defp with_refs(%{"call" => id} = entry, st) do
    missing = Enum.reject(entry["refs"] || [], &MapSet.member?(st.repl.bound, &1))

    Enum.reduce_while(missing, {:ok, st}, fn ref, {:ok, st} ->
      case st.out[ref] do
        %{"state" => "ok"} ->
          case send_row(entry_of(st, ref), st, :again) do
            {:ok, st} -> {:cont, {:ok, st}}
            {:lost, st} -> {:halt, {:skip, st, ref, "the REPL ended while #{ref} was evaluated again"}}
          end

        _ ->
          {:halt, {:skip, st, ref, nil}}
      end
    end)
    |> case do
      {:ok, st} ->
        {_, st} = send_row(entry, st, :row)
        st

      {:skip, st, ref, why} ->
        put(st, id, skipped(id, ref, why))
    end
  end

  defp entry_of(st, id), do: Enum.find(st.rec.entries, &(&1["call"] == id))

  # writes one row's code and waits for its result. `:row` records the
  # outcome; `:again` (a row written again for its variable) only binds it.
  defp send_row(%{"call" => id, "code" => code} = entry, st, why) do
    repl = st.repl
    deadline = System.monotonic_time(:millisecond) + (entry["timeout_ms"] || 5_000) + st.opts[:deadline_padding_ms]
    Repl.write(repl, code)

    case Repl.await(repl, &Markers.scan(&1, id), deadline) do
      {:ok, result, _} ->
        st = if result["outcome"] == "ok", do: %{st | repl: %{repl | bound: MapSet.put(repl.bound, id)}}, else: st
        st = if why == :row, do: put(st, id, from_eval(id, result, repl.n)), else: st

        # a REPL that stops a call by raising inside it is not trusted after a timeout
        if result["outcome"] == "timeout" and st.rec.launch["message"]["restart_after_timeout"] do
          Repl.kill(repl)
          {:ok, %{st | repl: nil}}
        else
          {:ok, st}
        end

      {:died, ending, out} ->
        st = %{st | repl: nil, restarts: st.restarts + 1}
        st = if why == :row, do: put(st, id, died(id, "ecdysis", ending, out, st.opts)), else: st
        {:lost, limit(st)}

      {:hung, _} ->
        Repl.kill(repl)
        st = %{st | repl: nil, restarts: st.restarts + 1}
        st = if why == :row, do: put(st, id, error(id, "ecdysis", "session_hung", session_name(repl.n))), else: st
        {:lost, limit(st)}
    end
  end

  defp limit(st) do
    if st.restarts > st.opts[:max_restarts],
      do: %{st | broken: {"max_restarts", "the REPL ended #{st.restarts} times (max_restarts #{st.opts[:max_restarts]})"}},
      else: st
  end

  # ---- sessions -------------------------------------------------------------

  defp session(%{repl: %Repl{}} = st), do: {:ok, st}

  defp session(st) do
    n = st.n + 1
    launch = st.rec.launch

    with {:ok, repl} <- Repl.start(launch, n),
         :ok <- ready(repl, launch["message"] || %{}, st.opts) do
      {:ok, %{st | repl: repl, n: n}}
    else
      # not counted against max_restarts: a REPL that cannot start will not
      # start for the next row either
      {:error, reason} -> {:error, %{st | n: n, broken: {"boot_failed", "the REPL did not start: #{format(reason)}"}}}
    end
  end

  defp ready(repl, message, opts) do
    deadline = System.monotonic_time(:millisecond) + opts[:boot_timeout_ms]

    with :ok <- wait_for(repl, message["ready_pattern"], deadline) do
      case message["ready_probe"] do
        nil ->
          :ok

        probe ->
          Repl.write(repl, probe)
          wait_for(repl, "XT_READY", deadline)
      end
    end
  end

  defp wait_for(_repl, nil, _deadline), do: :ok

  defp wait_for(repl, pattern, deadline) do
    case Repl.await(repl, &if(String.contains?(&1, pattern), do: {:ok, true}, else: :pending), deadline) do
      {:ok, _, _} -> :ok
      {:died, ending, out} -> {:error, {:ended_before_ready, ending, last_line(out)}}
      {:hung, _} -> Repl.kill(repl); {:error, :boot_timeout}
    end
  end

  defp close(repl, launch, opts) do
    case (launch["message"] || %{})["exit_input"] do
      nil -> :ok
      text -> Repl.write(repl, text)
    end

    deadline = System.monotonic_time(:millisecond) + opts[:exit_wait_ms]

    case Repl.await(repl, fn _ -> :pending end, deadline) do
      {:hung, _} -> Repl.kill(repl)
      _ -> :ok
    end
  end

  defp last_line(out), do: out |> String.split("\n", trim: true) |> List.last()
  defp format(reason) when is_binary(reason), do: reason
  defp format(reason), do: inspect(reason)

  # ---- the lines out: the Book's fields for a calc row's result -------------

  defp from_record(id, %{"outcome" => "ok"} = r),
    do: ok(id, "record", r, r["session_gen"])

  defp from_record(id, %{"outcome" => "skipped"} = r), do: skipped(id, r["ref"], nil) |> Map.put("source", "record")
  defp from_record(id, %{"outcome" => o} = r) when o in ["timeout", "max_heap"], do: error(id, "record", o, r["session_gen"])
  defp from_record(id, r), do: error(id, "record", r["error"], r["session_gen"])

  defp from_eval(id, %{"outcome" => "ok"} = r, n), do: ok(id, "ecdysis", r, session_name(n))
  defp from_eval(id, %{"outcome" => o}, n) when o in ["timeout", "max_heap"], do: error(id, "ecdysis", o, session_name(n))
  defp from_eval(id, r, n), do: error(id, "ecdysis", r["error"], session_name(n))

  defp session_name(n), do: "ecdysis/#{n}"

  defp ok(id, source, r, session) do
    %{"type" => "call", "id" => id, "source" => source, "state" => "ok", "result" => r["result"],
      "result_type" => r["result_type"], "repr" => r["repr"], "bin" => r["bin"], "compare" => r["compare"], "session" => session}
  end

  defp error(id, source, text, session),
    do: %{"type" => "call", "id" => id, "source" => source, "state" => "eval_error", "error" => text, "session" => session}

  # `output`: what the REPL printed after the row was written. Over
  # `output_bytes` (4 KB by default) its beginning and its end are kept,
  # half each -- a report says what happened first (a sanitizer's `ERROR:`
  # line) and how it ended last -- with the bytes left out between them
  # marked and counted (`truncated`, `omitted_bytes`; the whole is in the
  # record). Given as it is, not read: telling a sanitizer's report from
  # anything else is not ecdysis's to do
  defp died(id, source, ending, output, opts) do
    status = ending[:status] || ending["status"]
    signal = ending[:signal] || ending["signal"]
    text = if signal, do: "the REPL died: #{signal}", else: "the REPL died: exit #{status}"
    output = output || ""
    keep = opts[:output_bytes]
    half = div(keep, 2)

    died =
      if byte_size(output) > keep do
        head = head(output, half)
        tail = tail(output, half)
        omitted = byte_size(output) - byte_size(head) - byte_size(tail)
        %{"output" => head <> "\n[… #{omitted} bytes left out …]\n" <> tail, "truncated" => true, "omitted_bytes" => omitted}
      else
        %{"output" => output, "truncated" => false}
      end

    %{"type" => "call", "id" => id, "source" => source, "state" => "eval_error", "error" => text,
      "died" => Map.merge(%{"status" => status, "signal" => signal}, died)}
  end

  # the first / last `n` bytes, not cut inside a UTF-8 character
  defp head(bin, n) do
    bin = binary_part(bin, 0, n)
    drop = bin |> :binary.bin_to_list() |> Enum.reverse() |> Enum.take_while(&(&1 >= 0x80)) |> length()
    # a whole last character is kept: drop only an unfinished one
    if drop > 0 and String.valid?(bin), do: bin, else: binary_part(bin, 0, n - drop)
  end

  defp tail(bin, n) do
    bin = binary_part(bin, byte_size(bin) - n, n)
    drop = bin |> :binary.bin_to_list() |> Enum.take_while(&(&1 >= 0x80 and &1 < 0xC0)) |> length()
    binary_part(bin, drop, byte_size(bin) - drop)
  end

  defp skipped(id, ref, why) do
    line = %{"type" => "call", "id" => id, "source" => "ecdysis", "skipped" => ref}
    if why, do: Map.put(line, "why", why), else: line
  end

  defp not_evaluated(id, {reason, text}),
    do: %{"type" => "call", "id" => id, "source" => "ecdysis", "not_evaluated" => %{"reason" => reason, "text" => text}}
end
