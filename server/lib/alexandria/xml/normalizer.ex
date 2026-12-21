defmodule Alexandria.XML.Normalizer do
  @moduledoc """
  Converts a validated XML element tree into the exact Alexandria AST v1.0 map
  specified in `spec/schema/ast-v1-details.md`.

  Assigns deterministic, stable IDs to any document, section, or block missing
  an explicit `id` attribute so identical XML always normalizes to identical IDs.
  """

  @type element :: {:element, String.t(), [{String.t(), String.t()}], [node_t()], integer() | nil}
  @type text_node :: {:text, String.t(), integer() | nil}
  @type node_t :: element() | text_node()

  @doc """
  Normalizes a validated root `<document>` element into `{ast_map, node_count, summary_text}`.
  """
  @spec normalize(element()) :: {map(), pos_integer(), String.t() | nil}
  def normalize({:element, "document", attrs, children, _line}) do
    attr_map = Map.new(attrs)
    title = find_text(children, "title") || ""
    subtitle = find_optional_text(children, "subtitle")
    summary_elem = find_child(children, "summary")
    summary = if summary_elem, do: normalize_inline_children(elem_children(summary_elem)), else: nil
    summary_text = if summary, do: inline_to_plain_text(summary), else: nil

    meta =
      case find_child(children, "meta") do
        nil ->
          %{
            "authors" => [],
            "tags" => [],
            "status" => nil,
            "created" => nil,
            "updated" => nil
          }

        {:element, "meta", _, meta_children, _} ->
          %{
            "authors" =>
              meta_children
              |> find_children("author")
              |> Enum.map(&trimmed_text/1),
            "tags" =>
              meta_children
              |> find_children("tag")
              |> Enum.map(&trimmed_text/1),
            "status" => find_optional_text(meta_children, "status"),
            "created" => find_optional_text(meta_children, "created"),
            "updated" => find_optional_text(meta_children, "updated")
          }
      end

    explicit_ids = collect_explicit_ids({:element, "document", attrs, children, nil})
    state = %{used_ids: explicit_ids, counters: %{}}

    {doc_id, state} =
      case Map.get(attr_map, "id") do
        id when is_binary(id) and id != "" -> {id, state}
        _ -> {make_doc_id(title), state}
      end

    {sections, state} =
      children
      |> find_children("section")
      |> Enum.map_reduce(state, &normalize_section/2)

    references =
      case find_child(children, "references") do
        nil ->
          []

        {:element, "references", _, ref_children, _} ->
          ref_children
          |> find_children("reference")
          |> Enum.map(&normalize_reference/1)
      end

    ast = %{
      "version" => "1.0",
      "id" => doc_id,
      "lang" => Map.get(attr_map, "lang", "en"),
      "title" => title,
      "subtitle" => subtitle,
      "summary" => summary,
      "meta" => meta,
      "sections" => sections,
      "references" => references
    }

    node_count = count_ast_nodes(ast, state)
    {ast, node_count, blank_to_nil(summary_text)}
  end

  defp normalize_section({:element, "section", attrs, children, _}, state) do
    attr_map = Map.new(attrs)
    heading = find_text(children, "heading") || ""
    {id, state} = ensure_id(attr_map, "sec", state)

    block_children = Enum.filter(children, &block_element?/1)
    {blocks, state} = Enum.map_reduce(block_children, state, &normalize_block/2)

    section = %{
      "type" => "section",
      "id" => id,
      "heading" => heading,
      "children" => blocks
    }

    {section, state}
  end

  defp normalize_block({:element, "section", _, _, _} = el, state) do
    normalize_section(el, state)
  end

  defp normalize_block({:element, "paragraph", attrs, children, _}, state) do
    {id, state} = ensure_id(Map.new(attrs), "p", state)
    {%{"type" => "paragraph", "id" => id, "children" => normalize_inline_children(children)}, state}
  end

  defp normalize_block({:element, "list", attrs, children, _}, state) do
    attr_map = Map.new(attrs)
    {id, state} = ensure_id(attr_map, "list", state)
    ordered = Map.get(attr_map, "ordered", "false") in ["true", "1"]

    items =
      children
      |> find_children("item")
      |> Enum.map(fn {:element, "item", _, item_children, _} ->
        normalize_inline_children(item_children)
      end)

    {%{"type" => "list", "id" => id, "ordered" => ordered, "items" => items}, state}
  end

  defp normalize_block({:element, "comparison", attrs, children, _}, state) do
    attr_map = Map.new(attrs)
    {id, state} = ensure_id(attr_map, "cmp", state)
    label = blank_to_nil(Map.get(attr_map, "label"))

    plain =
      case find_child(children, "plain") do
        {:element, "plain", _, c, _} -> normalize_inline_children(c)
        nil -> []
      end

    technical =
      case find_child(children, "technical") do
        {:element, "technical", _, c, _} -> normalize_inline_children(c)
        nil -> []
      end

    {%{
       "type" => "comparison",
       "id" => id,
       "label" => label,
       "plain" => plain,
       "technical" => technical
     }, state}
  end

  defp normalize_block({:element, "code", attrs, children, _}, state) do
    attr_map = Map.new(attrs)
    {id, state} = ensure_id(attr_map, "code", state)

    {%{
       "type" => "code",
       "id" => id,
       "language" => blank_to_nil(Map.get(attr_map, "language")),
       "filename" => blank_to_nil(Map.get(attr_map, "filename")),
       "caption" => blank_to_nil(Map.get(attr_map, "caption")),
       "content" => raw_text(children)
     }, state}
  end

  defp normalize_block({:element, "figure", attrs, children, _}, state) do
    attr_map = Map.new(attrs)
    {id, state} = ensure_id(attr_map, "fig", state)

    caption =
      case find_child(children, "caption") do
        {:element, "caption", _, c, _} -> normalize_inline_children(c)
        nil -> nil
      end

    diagram =
      case find_child(children, "diagram") do
        {:element, "diagram", d_attrs, d_children, _} ->
          %{
            "format" => Map.new(d_attrs)["format"],
            "content" => raw_text(d_children)
          }

        nil ->
          nil
      end

    {%{
       "type" => "figure",
       "id" => id,
       "src" => blank_to_nil(Map.get(attr_map, "src")),
       "alt" => Map.get(attr_map, "alt", ""),
       "caption" => caption,
       "diagram" => diagram
     }, state}
  end

  defp normalize_block({:element, "table", attrs, children, _}, state) do
    attr_map = Map.new(attrs)
    {id, state} = ensure_id(attr_map, "tbl", state)
    caption = find_optional_text(children, "caption")

    columns =
      case find_child(children, "columns") do
        {:element, "columns", _, col_children, _} ->
          col_children
          |> find_children("column")
          |> Enum.map(fn {:element, "column", c_attrs, _, _} = col ->
            %{
              "label" => trimmed_text(col),
              "align" => Map.get(Map.new(c_attrs), "align", "left")
            }
          end)

        nil ->
          []
      end

    rows =
      children
      |> find_children("row")
      |> Enum.map(fn {:element, "row", _, row_children, _} ->
        row_children
        |> find_children("cell")
        |> Enum.map(fn {:element, "cell", _, cell_children, _} ->
          normalize_inline_children(cell_children)
        end)
      end)

    {%{
       "type" => "table",
       "id" => id,
       "caption" => caption,
       "columns" => columns,
       "rows" => rows
     }, state}
  end

  defp normalize_block({:element, "chart", attrs, children, _}, state) do
    attr_map = Map.new(attrs)
    {id, state} = ensure_id(attr_map, "chart", state)

    series =
      children
      |> find_children("series")
      |> Enum.map(fn {:element, "series", s_attrs, s_children, _} ->
        points =
          s_children
          |> find_children("point")
          |> Enum.map(fn {:element, "point", p_attrs, _, _} ->
            pm = Map.new(p_attrs)
            %{"label" => pm["label"], "value" => parse_number(pm["value"])}
          end)

        %{"name" => Map.new(s_attrs)["name"], "points" => points}
      end)

    {%{
       "type" => "chart",
       "id" => id,
       "chart_type" => Map.get(attr_map, "type"),
       "title" => find_optional_text(children, "title"),
       "caption" => find_optional_text(children, "caption"),
       "unit" => blank_to_nil(Map.get(attr_map, "unit")),
       "series" => series
     }, state}
  end

  defp normalize_block({:element, "callout", attrs, children, _}, state) do
    attr_map = Map.new(attrs)
    {id, state} = ensure_id(attr_map, "callout", state)

    paragraphs =
      children
      |> find_children("paragraph")
      |> Enum.map(fn {:element, "paragraph", _, p_children, _} ->
        normalize_inline_children(p_children)
      end)

    {%{
       "type" => "callout",
       "id" => id,
       "kind" => Map.get(attr_map, "kind"),
       "title" => find_optional_text(children, "title"),
       "paragraphs" => paragraphs
     }, state}
  end

  defp normalize_block({:element, "definition", attrs, children, _}, state) do
    attr_map = Map.new(attrs)
    {id, state} = ensure_id(attr_map, "def", state)
    term = find_text(children, "term") || ""

    meaning =
      case find_child(children, "meaning") do
        {:element, "meaning", _, m_children, _} -> normalize_inline_children(m_children)
        nil -> []
      end

    {%{
       "type" => "definition",
       "id" => id,
       "term" => term,
       "meaning" => meaning
     }, state}
  end

  defp normalize_block({:element, "quote", attrs, children, _}, state) do
    attr_map = Map.new(attrs)
    {id, state} = ensure_id(attr_map, "q", state)

    paragraphs =
      children
      |> find_children("paragraph")
      |> Enum.map(fn {:element, "paragraph", _, p_children, _} ->
        normalize_inline_children(p_children)
      end)

    {%{
       "type" => "quote",
       "id" => id,
       "paragraphs" => paragraphs,
       "attribution" => find_optional_text(children, "attribution")
     }, state}
  end

  defp normalize_block({:element, "math", attrs, children, _}, state) do
    attr_map = Map.new(attrs)
    {id, state} = ensure_id(attr_map, "math", state)

    {%{
       "type" => "math",
       "id" => id,
       "content" => String.trim(raw_text(children)),
       "caption" => blank_to_nil(Map.get(attr_map, "caption")),
       "display" => Map.get(attr_map, "display", "block")
     }, state}
  end

  defp normalize_reference({:element, "reference", attrs, children, _}) do
    %{
      "id" => Map.new(attrs)["id"],
      "title" => find_text(children, "title") || "",
      "authors" => find_optional_text(children, "authors"),
      "url" => find_optional_text(children, "url"),
      "year" => find_optional_text(children, "year"),
      "note" => find_optional_text(children, "note")
    }
  end

  @doc """
  Normalizes mixed inline children into a list of AST Inline maps.
  """
  def normalize_inline_children(children) do
    children
    |> Enum.map(&normalize_inline_node/1)
    |> merge_text_nodes()
    |> trim_boundary_whitespace()
    |> Enum.reject(fn
      %{"type" => "text", "text" => ""} -> true
      _ -> false
    end)
  end

  defp normalize_inline_node({:text, text, _}) do
    %{"type" => "text", "text" => collapse_ws(text)}
  end

  defp normalize_inline_node({:element, "strong", _, children, _}) do
    %{"type" => "strong", "children" => normalize_inline_children(children)}
  end

  defp normalize_inline_node({:element, "em", _, children, _}) do
    %{"type" => "em", "children" => normalize_inline_children(children)}
  end

  defp normalize_inline_node({:element, "inline-code", _, children, _}) do
    %{"type" => "code", "text" => raw_text(children)}
  end

  defp normalize_inline_node({:element, "inline-math", _, children, _}) do
    %{"type" => "math", "text" => raw_text(children)}
  end

  defp normalize_inline_node({:element, "link", attrs, children, _}) do
    am = Map.new(attrs)
    %{
      "type" => "link",
      "href" => Map.get(am, "href", ""),
      "title" => blank_to_nil(Map.get(am, "title")),
      "text" => collapse_and_trim(raw_text(children))
    }
  end

  defp normalize_inline_node({:element, "cite", attrs, children, _}) do
    am = Map.new(attrs)
    %{
      "type" => "cite",
      "ref" => Map.get(am, "ref", ""),
      "text" => collapse_and_trim(raw_text(children))
    }
  end

  defp normalize_inline_node({:element, "term", attrs, children, _}) do
    am = Map.new(attrs)
    %{
      "type" => "term",
      "ref" => blank_to_nil(Map.get(am, "ref")),
      "text" => collapse_and_trim(raw_text(children))
    }
  end

  defp merge_text_nodes(nodes) do
    Enum.reduce(nodes, [], fn
      %{"type" => "text", "text" => t}, [%{"type" => "text", "text" => prev} | rest] ->
        [%{"type" => "text", "text" => collapse_ws(prev <> t)} | rest]

      node, acc ->
        [node | acc]
    end)
    |> Enum.reverse()
  end

  defp trim_boundary_whitespace([]), do: []

  defp trim_boundary_whitespace(nodes) do
    nodes
    |> trim_leading_text()
    |> Enum.reverse()
    |> trim_leading_text()
    |> Enum.reverse()
  end

  defp trim_leading_text([%{"type" => "text", "text" => t} | rest]) do
    [%{"type" => "text", "text" => String.trim_leading(t)} | rest]
  end

  defp trim_leading_text(list), do: list

  defp inline_to_plain_text(inlines) do
    inlines
    |> Enum.map(fn
      %{"type" => "text", "text" => t} -> t
      %{"type" => "code", "text" => t} -> t
      %{"type" => "link", "text" => t} -> t
      %{"type" => "cite", "text" => t} -> t
      %{"type" => "term", "text" => t} -> t
      %{"children" => c} -> inline_to_plain_text(c)
      _ -> ""
    end)
    |> Enum.join("")
    |> collapse_and_trim()
  end

  defp block_element?({:element, name, _, _, _}) do
    name in ~w(paragraph list comparison code figure table chart callout definition quote math section)
  end

  defp block_element?(_), do: false

  defp elem_children({:element, _, _, children, _}), do: children

  defp find_child(children, name) do
    Enum.find(children, fn
      {:element, ^name, _, _, _} -> true
      _ -> false
    end)
  end

  defp find_children(children, name) do
    Enum.filter(children, fn
      {:element, ^name, _, _, _} -> true
      _ -> false
    end)
  end

  defp find_text(children, name) do
    case find_child(children, name) do
      nil -> nil
      el -> trimmed_text(el)
    end
  end

  defp find_optional_text(children, name) do
    case find_text(children, name) do
      nil -> nil
      "" -> nil
      text -> text
    end
  end

  defp trimmed_text({:element, _, _, children, _}) do
    children |> raw_text() |> collapse_and_trim()
  end

  defp raw_text(children) do
    children
    |> Enum.map(fn
      {:text, t, _} -> t
      {:element, _, _, nested, _} -> raw_text(nested)
    end)
    |> IO.iodata_to_binary()
  end

  defp collapse_ws(str), do: String.replace(str, ~r/\s+/u, " ")
  defp collapse_and_trim(str), do: str |> collapse_ws() |> String.trim()

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(str) when is_binary(str) do
    case String.trim(str) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp parse_number(str) when is_binary(str) do
    trimmed = String.trim(str)

    case Float.parse(trimmed) do
      {val, ""} ->
        if val == Float.floor(val) and not String.contains?(trimmed, [".", "e", "E"]) do
          trunc(val)
        else
          val
        end

      _ ->
        0
    end
  end

  defp collect_explicit_ids({:element, _, attrs, children, _}) do
    own =
      case List.keyfind(attrs, "id", 0) do
        {"id", id} when is_binary(id) and id != "" -> MapSet.new([id])
        _ -> MapSet.new()
      end

    Enum.reduce(children, own, fn
      {:element, _, _, _, _} = child, acc -> MapSet.union(acc, collect_explicit_ids(child))
      _, acc -> acc
    end)
  end

  defp ensure_id(attr_map, prefix, state) do
    case Map.get(attr_map, "id") do
      id when is_binary(id) and id != "" ->
        {id, state}

      _ ->
        next_unique_id(prefix, state)
    end
  end

  defp next_unique_id(prefix, %{used_ids: used, counters: counters} = state) do
    n = Map.get(counters, prefix, 0) + 1
    candidate = "#{prefix}-#{n}"
    counters = Map.put(counters, prefix, n)

    if MapSet.member?(used, candidate) do
      next_unique_id(prefix, %{state | counters: counters})
    else
      {candidate, %{used_ids: MapSet.put(used, candidate), counters: counters}}
    end
  end

  defp make_doc_id(title) do
    slug =
      title
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")
      |> String.slice(0, 40)

    if slug == "", do: "doc-untitled", else: "doc-#{slug}"
  end

  defp count_ast_nodes(ast, _state) do
    1 + count_sections(ast["sections"]) + length(ast["references"])
  end

  defp count_sections(sections) do
    Enum.reduce(sections, 0, fn section, acc ->
      acc + 1 + count_blocks(section["children"])
    end)
  end

  defp count_blocks(blocks) do
    Enum.reduce(blocks, 0, fn
      %{"type" => "section", "children" => children}, acc -> acc + 1 + count_blocks(children)
      _block, acc -> acc + 1
    end)
  end
end
