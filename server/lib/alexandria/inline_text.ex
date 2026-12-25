defmodule Alexandria.InlineText do
  @moduledoc "The plain text of inline AST content, for headings, labels and summaries."

  def to_plain(inlines) do
    inlines
    |> Enum.map_join("", &text/1)
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  defp text(%{"text" => text}), do: text
  defp text(%{"children" => children}), do: Enum.map_join(children, "", &text/1)
  defp text(_), do: ""
end
