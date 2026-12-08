defmodule Ecdysis.RunTest do
  use ExUnit.Case, async: true

  alias Ecdysis.{Record, Run}

  @fake Path.expand("fake_repl.sh", __DIR__)

  # a record of one pass, as Xipe Totec writes it (format 1)
  defp record(entries, events, results) do
    lines =
      [%{"type" => "pass", "format" => 1, "pass" => "P", "language" => "fake"}] ++
        for({id, code, refs} <- entries, do: %{"type" => "entry", "call" => id, "code" => code <> "\n", "refs" => refs, "timeout_ms" => 1_000}) ++
        [%{"type" => "launch", "session" => 1, "argv" => ["/bin/sh", @fake], "cwd" => System.tmp_dir!(), "env" => %{},
           "message" => %{"ready_probe" => "probe\n", "exit_input" => "quit\n"}}] ++
        events ++
        for({id, r} <- results, do: Map.merge(%{"type" => "result", "call" => id}, r)) ++
        [%{"type" => "end"}]

    {:ok, rec} = Record.from_lines(lines)
    rec
  end

  defp ok(v), do: %{"outcome" => "ok", "repr" => "exact", "result" => v, "result_type" => "int", "compare" => "none", "session_gen" => "P"}
  @hung %{"outcome" => "error", "error" => "session_hung"}
  @aborted %{"outcome" => "aborted"}
  @segv_then_kill [%{"type" => "exit", "session" => 1, "status" => 139, "signal" => "SIGSEGV"}, %{"type" => "kill", "session" => 1}]

  defp by_id(lines), do: Map.new(lines, &{&1["id"], &1})

  test "the REPL died on c2: c2 is died with the signal; the rows never evaluated are, c1 written again for c4" do
    rec =
      record(
        [{"c1", "ok c1 1", []}, {"c2", "segv c2", []}, {"c3", "ok c3 3", []}, {"c4", "need c1 c4 4", ["c1"]}],
        @segv_then_kill,
        [{"c1", ok("1")}, {"c2", @hung}, {"c3", @aborted}, {"c4", @aborted}]
      )

    out = Run.run(rec)
    assert Enum.map(out, & &1["id"]) == ~w(c1 c2 c3 c4)
    o = by_id(out)
    assert %{"source" => "record", "state" => "ok", "result" => "1", "session" => "P"} = o["c1"]
    assert o["c2"] == %{"type" => "call", "id" => "c2", "source" => "record", "state" => "eval_error",
                        "error" => "the REPL died: SIGSEGV", "died" => %{"status" => 139, "signal" => "SIGSEGV"}}
    assert %{"source" => "ecdysis", "state" => "ok", "result" => "3", "session" => "ecdysis/1"} = o["c3"]
    assert %{"source" => "ecdysis", "state" => "ok", "result" => "4"} = o["c4"]
  end

  test "a row that really hung (killed before it ended) stays session_hung" do
    events = [%{"type" => "kill", "session" => 1}, %{"type" => "exit", "session" => 1, "status" => 137, "signal" => "SIGKILL"}]
    rec = record([{"c1", "hang c1", []}], events, [{"c1", @hung}])
    assert [%{"id" => "c1", "source" => "record", "error" => "session_hung"} = line] = Run.run(rec)
    refute Map.has_key?(line, "died")
  end

  test "a death while ecdysis evaluates: a new REPL for the next row" do
    rec =
      record(
        [{"c1", "segv c1", []}, {"c2", "segv c2", []}, {"c3", "ok c3 3", []}],
        @segv_then_kill,
        [{"c1", @hung}, {"c2", @aborted}, {"c3", @aborted}]
      )

    o = by_id(Run.run(rec))
    assert o["c1"]["source"] == "record"
    assert %{"source" => "ecdysis", "died" => %{"signal" => "SIGSEGV", "status" => 139}} = o["c2"]
    assert %{"state" => "ok", "result" => "3", "session" => "ecdysis/2"} = o["c3"]
  end

  test "after max_restarts the rows left are not evaluated" do
    rec =
      record(
        [{"c1", "segv c1", []}, {"c2", "segv c2", []}, {"c3", "segv c3", []}, {"c4", "ok c4 4", []}],
        @segv_then_kill,
        [{"c1", @hung}, {"c2", @aborted}, {"c3", @aborted}, {"c4", @aborted}]
      )

    o = by_id(Run.run(rec, max_restarts: 1))
    assert o["c2"]["died"] && o["c3"]["died"]
    assert o["c4"]["not_evaluated"] =~ "max_restarts 1"
  end

  test "a hang while ecdysis evaluates: killed at the deadline, session_hung, and on" do
    rec = record([{"c1", "segv c1", []}, {"c2", "hang c2", []}, {"c3", "ok c3 3", []}], @segv_then_kill,
                 [{"c1", @hung}, {"c2", @aborted}, {"c3", @aborted}])

    o = by_id(Run.run(rec, deadline_padding_ms: 0))
    assert %{"source" => "ecdysis", "error" => "session_hung", "session" => "ecdysis/1"} = o["c2"]
    assert %{"result" => "3", "session" => "ecdysis/2"} = o["c3"]
  end

  test "an error, and a row referring to a row that was not ok" do
    rec = record([{"c1", "segv c1", []}, {"c2", "fail c2", []}, {"c3", "need c2 c3 3", ["c2"]}], @segv_then_kill,
                 [{"c1", @hung}, {"c2", @aborted}, {"c3", @aborted}])

    o = by_id(Run.run(rec))
    assert %{"state" => "eval_error", "error" => "boom"} = o["c2"]
    assert o["c3"] == %{"type" => "call", "id" => "c3", "source" => "ecdysis", "skipped" => "c2"}
  end

  test "rows left out before the pass come last, from the record" do
    rec = record([{"c1", "ok c1 1", []}], [], [{"c1", ok("1")}, {"c0", %{"outcome" => "skipped", "ref" => "c9"}}])
    assert [%{"id" => "c1"}, %{"id" => "c0", "skipped" => "c9", "source" => "record"}] = Run.run(rec)
  end

  test "records that are not read" do
    pass = %{"type" => "pass", "format" => 1}
    assert Record.from_lines([pass, %{"type" => "entry"}]) == {:error, :cut_short}
    assert Record.from_lines([pass, %{"type" => "cancelled"}, %{"type" => "end"}]) == {:error, :cancelled}
    assert Record.from_lines([%{pass | "format" => 2}, %{"type" => "end"}]) == {:error, {:unsupported_format, 2}}
    assert Record.from_lines([%{"type" => "end"}]) == {:error, :not_a_record}
  end
end
