defmodule Ecdysis.Markers do
  @moduledoc """
  Reading one row's result out of a REPL's output: the markers every one of
  Xipe Totec's languages prints (D-markers), and the `key=value` body
  between them. Copied from xipe_totec (`lib/repl/eval/scan.exs`,
  `field_drip/elixir.exs`, `result.exs`): every language there reads its
  body the same way.

      XT_BEGIN_<id>
      repr=exact
      type=int
      compare=none
      display=5
      XT_END_<id>

  or one line `XT_ERROR_<id> timeout` / `max_heap` / `crash <reason>`.
  """

  @spec scan(String.t(), String.t()) :: :pending | {:ok, map()}
  def scan(buffer, call_id) do
    begin_marker = "XT_BEGIN_#{call_id}\n"
    end_marker = "\nXT_END_#{call_id}"

    cond do
      String.contains?(buffer, begin_marker) and String.contains?(buffer, end_marker) ->
        [_, after_begin] = String.split(buffer, begin_marker, parts: 2)
        [body, _] = String.split(after_begin, end_marker, parts: 2)
        {:ok, success(fields(body))}

      match = Regex.run(~r/XT_ERROR_#{Regex.escape(call_id)} (.*)\n/, buffer) ->
        {:ok, error(Enum.at(match, 1))}

      true ->
        :pending
    end
  end

  defp fields(body) do
    body
    |> String.split("\n", trim: true)
    |> Map.new(fn line ->
      case String.split(line, "=", parts: 2) do
        [k, v] -> {k, v}
        [k] -> {k, ""}
      end
    end)
  end

  # the outcome in the shape of the record's `result` lines (the Book's names)
  defp success(f) do
    %{"outcome" => "ok", "repr" => f["repr"], "result" => f["display"], "result_type" => f["type"],
      "compare" => f["compare"] || "none", "bin" => f["bin_base64"]}
  end

  defp error("timeout"), do: %{"outcome" => "timeout"}
  defp error("max_heap"), do: %{"outcome" => "max_heap"}
  defp error("crash " <> reason), do: %{"outcome" => "error", "error" => reason}
  defp error(other), do: %{"outcome" => "error", "error" => other}
end
