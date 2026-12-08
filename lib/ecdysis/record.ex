defmodule Ecdysis.Record do
  @moduledoc """
  Reads one pass of Xipe Totec's evaluation record (format 1; the format and
  why it exists: xipe_totec's `document/verification/lib-repl-sender_record.exs.md`,
  D-eval-record).

  Besides the lines themselves, it works out the one thing the record does
  not say in so many words: which row the REPL died on. Xipe Totec reads a
  death as a hang -- the row waits out its deadline and is `session_hung`,
  then the session is killed. So a row is taken to have died when its
  result is `session_hung` and its session has an `exit` *before* any
  `kill` or `interrupt` of that session (the REPL ended by itself). A
  `session_hung` row whose session was killed first really hung, and stays
  as it is.
  """

  alias Ecdysis.JSONL

  defstruct [:pass, :language, :entries, :launch, :results, :died]

  @type t :: %__MODULE__{
          pass: String.t(),
          language: String.t(),
          entries: [map()],
          launch: map() | nil,
          results: %{String.t() => map()},
          died: nil | %{call: String.t(), session: integer(), status: term(), signal: String.t() | nil}
        }

  @spec load(Path.t()) :: {:ok, t()} | {:error, term()}
  def load(path) do
    with {:ok, lines, broken} <- JSONL.read(path), do: from_lines(lines, broken)
  end

  @doc false
  def from_lines(lines, broken \\ []) do
    types = Enum.map(lines, & &1["type"])

    cond do
      lines == [] or hd(types) != "pass" -> {:error, :not_a_record}
      hd(lines)["format"] != 1 -> {:error, {:unsupported_format, hd(lines)["format"]}}
      "cancelled" in types -> {:error, :cancelled}
      List.last(types) != "end" or broken != [] -> {:error, :cut_short}
      true -> {:ok, build(lines)}
    end
  end

  defp build([pass | _] = lines) do
    results = for %{"type" => "result", "call" => c} = r <- lines, into: %{}, do: {c, r}

    %__MODULE__{
      pass: pass["pass"],
      language: pass["language"],
      entries: for(%{"type" => "entry"} = e <- lines, do: e),
      launch: Enum.find(lines, &(&1["type"] == "launch")),
      results: results,
      died: died(lines, results)
    }
  end

  defp died(lines, results) do
    {_, death} =
      Enum.reduce(lines, {MapSet.new(), nil}, fn
        %{"type" => t, "session" => s}, {stopped, death} when t in ["kill", "interrupt"] ->
          {MapSet.put(stopped, s), death}

        %{"type" => "exit", "session" => s} = e, {stopped, death} ->
          if MapSet.member?(stopped, s), do: {stopped, death}, else: {stopped, death || e}

        _, acc ->
          acc
      end)

    hung = Enum.find(Map.values(results), &(&1["outcome"] == "error" and String.starts_with?(&1["error"] || "", "session_hung")))

    if death && hung,
      do: %{call: hung["call"], session: death["session"], status: death["status"], signal: death["signal"]},
      else: nil
  end
end
