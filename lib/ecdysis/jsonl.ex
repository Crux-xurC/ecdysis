defmodule Ecdysis.JSONL do
  @moduledoc """
  JSON Lines: one JSON object a line.

  Reading skips blank lines and lines that do not parse as a JSON object,
  as Xipe Totec's own loader does for its Book (a crash while writing can
  leave a broken last line); the skipped line numbers are returned so a
  caller can say so.
  """

  @doc "Read `path`: `{:ok, objects, skipped_line_numbers}` or `{:error, reason}`."
  @spec read(Path.t()) :: {:ok, [map()], [pos_integer()]} | {:error, term()}
  def read(path) do
    case File.read(path) do
      {:ok, text} -> parse(text)
      {:error, reason} -> {:error, {reason, path}}
    end
  end

  @doc false
  def parse(text) do
    {objects, skipped} =
      text
      |> String.split("\n")
      |> Enum.with_index(1)
      |> Enum.reduce({[], []}, fn {line, n}, {objs, skip} ->
        case String.trim(line) do
          "" ->
            {objs, skip}

          trimmed ->
            case JSON.decode(trimmed) do
              {:ok, %{} = obj} -> {[obj | objs], skip}
              _ -> {objs, [n | skip]}
            end
        end
      end)

    {:ok, Enum.reverse(objects), Enum.reverse(skipped)}
  end

  @doc "Write `objects` to `path`, one a line, keys in sorted order (stable diffs)."
  @spec write(Path.t(), [map()]) :: :ok
  def write(path, objects) do
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, Enum.map(objects, &[encode(&1), "\n"]))
  end

  @doc "One object as one line of JSON, keys in sorted order."
  def encode(map) do
    body =
      map
      |> Enum.sort_by(fn {k, _} -> k end)
      |> Enum.map_join(",", fn {k, v} -> JSON.encode!(k) <> ":" <> JSON.encode!(v) end)

    "{" <> body <> "}"
  end
end
