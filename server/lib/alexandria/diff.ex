defmodule Alexandria.Diff do
  @moduledoc """
  Pure-Elixir structured line diffing powered by OTP's `List.myers_difference/2`.
  Computes unified line diffs and stats between any two immutable document versions.
  """

  @type diff_line :: %{
          type: :eq | :ins | :del,
          text: String.t(),
          old_line: integer() | nil,
          new_line: integer() | nil
        }

  @spec diff_texts(String.t(), String.t(), keyword()) :: %{
          lines: [diff_line()],
          stats: %{added: non_neg_integer(), removed: non_neg_integer(), unchanged: non_neg_integer()},
          identical: boolean()
        }
  def diff_texts(old_text, new_text, opts \\ []) when is_binary(old_text) and is_binary(new_text) do
    max_lines = Keyword.get(opts, :max_lines, 2_000)
    old_lines = String.split(old_text, "\n") |> Enum.take(max_lines)
    new_lines = String.split(new_text, "\n") |> Enum.take(max_lines)

    ops = List.myers_difference(old_lines, new_lines)

    {rev_lines, _old_n, _new_n, added, removed, unchanged} =
      Enum.reduce(ops, {[], 1, 1, 0, 0, 0}, fn
        {:eq, chunk}, {acc, old_n, new_n, add_c, rem_c, eq_c} ->
          Enum.reduce(chunk, {acc, old_n, new_n, add_c, rem_c, eq_c}, fn line, {a, on, nn, ac, rc, ec} ->
            {[%{type: :eq, text: line, old_line: on, new_line: nn} | a], on + 1, nn + 1, ac, rc, ec + 1}
          end)

        {:del, chunk}, {acc, old_n, new_n, add_c, rem_c, eq_c} ->
          Enum.reduce(chunk, {acc, old_n, new_n, add_c, rem_c, eq_c}, fn line, {a, on, nn, ac, rc, ec} ->
            {[%{type: :del, text: line, old_line: on, new_line: nil} | a], on + 1, nn, ac, rc + 1, ec}
          end)

        {:ins, chunk}, {acc, old_n, new_n, add_c, rem_c, eq_c} ->
          Enum.reduce(chunk, {acc, old_n, new_n, add_c, rem_c, eq_c}, fn line, {a, on, nn, ac, rc, ec} ->
            {[%{type: :ins, text: line, old_line: nil, new_line: nn} | a], on, nn + 1, ac + 1, rc, ec}
          end)
      end)

    %{
      lines: Enum.reverse(rev_lines),
      stats: %{added: added, removed: removed, unchanged: unchanged},
      identical: added == 0 and removed == 0
    }
  end

  @spec diff_versions_meta(map(), map()) :: map()
  def diff_versions_meta(old_v, new_v) do
    %{
      title_changed: old_v.title != new_v.title,
      old_title: old_v.title,
      new_title: new_v.title,
      subtitle_changed: old_v.subtitle != new_v.subtitle,
      node_count_delta: (new_v.node_count || 0) - (old_v.node_count || 0),
      tags_added: (new_v.tags || []) -- (old_v.tags || []),
      tags_removed: (old_v.tags || []) -- (new_v.tags || [])
    }
  end

  @doc """
  Formats a diff result as a classic unified diff string for CLI/API output.
  """
  def to_unified(diff, from_label, to_label) do
    header = "--- #{from_label}\n+++ #{to_label}\n"

    body =
      diff.lines
      |> Enum.map(fn
        %{type: :eq, text: t} -> " " <> t
        %{type: :del, text: t} -> "-" <> t
        %{type: :ins, text: t} -> "+" <> t
      end)
      |> Enum.join("\n")

    header <> body <> "\n"
  end
end
