defmodule Ecdysis.CLI do
  @moduledoc "`ecdysis <record.jsonl> [--max-restarts N] [--output-bytes N]`: the rows, one JSON object a line, on standard output."

  @usage "usage: ecdysis <record.jsonl> [--max-restarts N] [--output-bytes N]"

  def main(argv) do
    case OptionParser.parse(argv, strict: [max_restarts: :integer, output_bytes: :integer]) do
      {opts, [path], []} ->
        case Ecdysis.Record.load(path) do
          {:ok, rec} ->
            for line <- Ecdysis.Run.run(rec, opts), do: IO.puts(Ecdysis.JSONL.encode(line))

          {:error, reason} ->
            IO.puts(:stderr, "ecdysis: #{path}: #{inspect(reason)}")
            System.halt(1)
        end

      _ ->
        IO.puts(:stderr, @usage)
        System.halt(2)
    end
  end
end
