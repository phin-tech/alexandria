defmodule Alexandria.XML.Incorporator do
  @moduledoc """
  Pure, entity-safe XML proposal incorporator.

  Inserts accepted or revised `definition`, `footnote`, and `revision` proposals
  into semantic XML v1.0 documents without allowing raw XML/script injection.
  All interpolated text is XML-entity-escaped and stripped of invalid XML 1.0
  control characters. Existing formatting and comments are preserved.
  """

  alias Alexandria.Documents.Annotation

  @type proposal :: map() | Annotation.t()

  @doc """
  Applies a list of proposals to `xml` and returns `{:ok, updated_xml, applied_list}`.

  - `definition` proposals become `<definition id="def-prop-..."><term>...</term><meaning>...</meaning></definition>`
  - `footnote` and `revision` proposals become `<callout id="note-prop-..." kind="note"><title>...</title><paragraph>...</paragraph></callout>`
  - `comment` proposals are ignored.
  - Each block is inserted inside the innermost `<section>` containing the proposal's
    `node_id`, or at the end of the last `<section>` if the target node is not found.
  """
  @spec apply_proposals(binary(), [proposal()]) :: {:ok, binary(), [map()]} | {:error, term()}
  def apply_proposals(xml, proposals) when is_binary(xml) and is_list(proposals) do
    eligible =
      Enum.filter(proposals, fn p ->
        kind = fetch(p, :kind)
        kind in ["definition", "footnote", "revision"]
      end)

    if eligible == [] do
      {:ok, xml, []}
    else
      %{sections: sections, id_to_section: id_to_section, existing_ids: existing_ids} =
        index_document(xml)

      case sections do
        [] ->
          {:error, :no_sections_found}

        _ ->
          last_section = List.last(sections)

          {insertions_by_offset, _used_ids, applied} =
            Enum.reduce(eligible, {%{}, existing_ids, []}, fn proposal, {acc, used_ids, done} ->
              node_id = fetch(proposal, :node_id)
              target_section = Map.get(id_to_section, node_id) || last_section
              {xml_fragment, elem_id, next_ids} = build_fragment(proposal, used_ids)
              offset = target_section.close_start
              indent = target_section.indent

              indented_fragment =
                "\n" <> indent <> "  " <> String.replace(xml_fragment, "\n", "\n" <> indent <> "  ")

              updated_acc =
                Map.update(acc, offset, [indented_fragment], fn existing ->
                  existing ++ [indented_fragment]
                end)

              entry = %{
                proposal_id: fetch(proposal, :id),
                kind: fetch(proposal, :kind),
                node_id: node_id,
                inserted_id: elem_id,
                section_id: target_section.id
              }

              {updated_acc, next_ids, [entry | done]}
            end)

          updated_xml =
            insertions_by_offset
            |> Enum.sort_by(fn {offset, _} -> offset end, :desc)
            |> Enum.reduce(xml, fn {offset, fragments}, current ->
              before = binary_part(current, 0, offset)
              after_part = binary_part(current, offset, byte_size(current) - offset)
              indent = trailing_indent(before)
              clean_before = String.trim_trailing(before, " ") |> String.trim_trailing("\t")
              insertion = Enum.join(fragments, "")
              sep = if clean_before == "" or String.ends_with?(clean_before, "\n"), do: "", else: "\n"
              clean_before <> sep <> String.trim_leading(insertion, "\n") <> "\n" <> indent <> after_part
            end)

          {:ok, updated_xml, Enum.reverse(applied)}
      end
    end
  end

  def apply_proposals(_, _), do: {:error, :invalid_input}

  @doc """
  Escapes arbitrary untrusted text for safe XML element text content and strips
  invalid XML 1.0 control characters.
  """
  @spec escape_xml(binary() | nil) :: binary()
  def escape_xml(nil), do: ""

  def escape_xml(text) when is_binary(text) do
    text
    |> strip_xml_control_chars()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end

  def escape_xml(other), do: other |> to_string() |> escape_xml()

  defp strip_xml_control_chars(str) do
    # XML 1.0 allows #x9 (tab), #xA (LF), #xD (CR), #x20-#xD7FF, #xE000-#xFFFD, #x10000-#x10FFFF
    str
    |> String.to_charlist()
    |> Enum.filter(fn cp ->
      cp == 0x09 or cp == 0x0A or cp == 0x0D or
        (cp >= 0x20 and cp <= 0xD7FF) or
        (cp >= 0xE000 and cp <= 0xFFFD) or
        (cp >= 0x10000 and cp <= 0x10FFFF)
    end)
    |> List.to_string()
  end

  defp build_fragment(proposal, used_ids) do
    kind = fetch(proposal, :kind)
    raw_id = fetch(proposal, :id)
    short = short_id_token(raw_id)

    case kind do
      "definition" ->
        {elem_id, next_ids} = unique_id("def-prop-#{short}", used_ids)
        term = (fetch(proposal, :resolution_term) || fetch(proposal, :term) || "") |> single_line() |> escape_xml()
        meaning = (fetch(proposal, :resolution_body) || fetch(proposal, :body) || "") |> escape_xml()

        frag =
          "<definition id=\"#{elem_id}\">\n" <>
            "  <term>#{term}</term>\n" <>
            "  <meaning>#{meaning}</meaning>\n" <>
            "</definition>"

        {frag, elem_id, next_ids}

      kind when kind in ["footnote", "revision"] ->
        {elem_id, next_ids} = unique_id("note-prop-#{short}", used_ids)
        raw_title = fetch(proposal, :resolution_title) || fetch(proposal, :title)
        title = if is_binary(raw_title), do: single_line(raw_title), else: ""
        body = (fetch(proposal, :resolution_body) || fetch(proposal, :body) || "") |> escape_xml()

        title_xml =
          cond do
            title != "" -> "  <title>#{escape_xml(title)}</title>\n"
            kind == "revision" -> "  <title>Revision note</title>\n"
            true -> "  <title>Footnote</title>\n"
          end

        frag =
          "<callout id=\"#{elem_id}\" kind=\"note\">\n" <>
            title_xml <>
            "  <paragraph>#{body}</paragraph>\n" <>
            "</callout>"

        {frag, elem_id, next_ids}
    end
  end

  defp single_line(str) when is_binary(str) do
    str
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp short_id_token(id) when is_binary(id) and id != "" do
    token =
      id
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]/, "")
      |> String.slice(0, 8)

    if token == "", do: "item", else: token
  end

  defp short_id_token(_), do: "item"

  defp unique_id(base, used_ids) do
    if MapSet.member?(used_ids, base) do
      find_unique_id(base, 2, used_ids)
    else
      {base, MapSet.put(used_ids, base)}
    end
  end

  defp find_unique_id(base, n, used_ids) do
    candidate = "#{base}-#{n}"

    if MapSet.member?(used_ids, candidate) do
      find_unique_id(base, n + 1, used_ids)
    else
      {candidate, MapSet.put(used_ids, candidate)}
    end
  end

  defp fetch(%_{} = struct, key), do: Map.get(struct, key)

  defp fetch(map, key) when is_map(map) do
    Map.get(map, key) || Map.get(map, Atom.to_string(key))
  end

  # ---------------------------------------------------------------------------
  # Lightweight linear XML scanner for section ranges & element IDs
  # ---------------------------------------------------------------------------

  defp index_document(xml) do
    state = %{
      section_stack: [],
      completed_sections: [],
      id_to_section_ref: %{},
      existing_ids: MapSet.new(),
      next_ref: 0
    }

    final = scan(xml, 0, byte_size(xml), state)

    # Sort completed sections by their close_start offset ascending so List.last/1
    # reliably returns the last section in document order.
    sections = Enum.sort_by(final.completed_sections, & &1.close_start)
    sections_by_ref = Map.new(sections, fn s -> {s.ref, s} end)

    id_to_section =
      Map.new(final.id_to_section_ref, fn {id, ref} ->
        {id, Map.get(sections_by_ref, ref)}
      end)
      |> Enum.reject(fn {_k, v} -> is_nil(v) end)
      |> Map.new()

    %{
      sections: sections,
      id_to_section: id_to_section,
      existing_ids: final.existing_ids
    }
  end

  defp scan(xml, pos, len, state) when pos >= len do
    _ = xml
    state
  end

  defp scan(xml, pos, len, state) do
    rest = binary_part(xml, pos, len - pos)

    case :binary.match(rest, "<") do
      :nomatch ->
        state

      {rel, 1} ->
        lt = pos + rel
        after_lt = binary_part(xml, lt, len - lt)

        cond do
          String.starts_with?(after_lt, "<!--") ->
            case :binary.match(after_lt, "-->") do
              {cpos, 3} -> scan(xml, lt + cpos + 3, len, state)
              :nomatch -> state
            end

          String.starts_with?(after_lt, "<![CDATA[") ->
            case :binary.match(after_lt, "]]>") do
              {cpos, 3} -> scan(xml, lt + cpos + 3, len, state)
              :nomatch -> state
            end

          String.starts_with?(after_lt, "<?") ->
            case :binary.match(after_lt, "?>") do
              {ppos, 2} -> scan(xml, lt + ppos + 2, len, state)
              :nomatch -> state
            end

          String.starts_with?(after_lt, "</") ->
            case :binary.match(after_lt, ">") do
              {gt_rel, 1} ->
                tag_name =
                  binary_part(after_lt, 2, gt_rel - 2)
                  |> String.trim()

                next_state =
                  if tag_name == "section" do
                    pop_section(xml, lt, state)
                  else
                    state
                  end

                scan(xml, lt + gt_rel + 1, len, next_state)

              :nomatch ->
                state
            end

          true ->
            case find_tag_end(after_lt, 1, byte_size(after_lt), nil) do
              {:ok, gt_rel, self_closing?} ->
                inner = binary_part(after_lt, 1, gt_rel - 1)
                {tag_name, attrs_str} = split_tag(inner)
                elem_id = extract_id_attr(attrs_str)

                state =
                  if is_binary(elem_id) do
                    %{state | existing_ids: MapSet.put(state.existing_ids, elem_id)}
                  else
                    state
                  end

                state =
                  cond do
                    tag_name == "section" and not self_closing? ->
                      ref = state.next_ref

                      id_map =
                        if is_binary(elem_id),
                          do: Map.put(state.id_to_section_ref, elem_id, ref),
                          else: state.id_to_section_ref

                      entry = %{ref: ref, id: elem_id, indent: leading_indent(xml, lt)}

                      %{
                        state
                        | section_stack: [entry | state.section_stack],
                          id_to_section_ref: id_map,
                          next_ref: ref + 1
                      }

                    is_binary(elem_id) and state.section_stack != [] ->
                      top = hd(state.section_stack)
                      %{state | id_to_section_ref: Map.put(state.id_to_section_ref, elem_id, top.ref)}

                    true ->
                      state
                  end

                scan(xml, lt + gt_rel + 1, len, state)

              :error ->
                state
            end
        end
    end
  end

  defp pop_section(_xml, close_start, %{section_stack: [top | rest]} = state) do
    completed = Map.put(top, :close_start, close_start)
    %{state | section_stack: rest, completed_sections: [completed | state.completed_sections]}
  end

  defp pop_section(_xml, _close_start, state), do: state

  defp find_tag_end(_bin, idx, len, _quote) when idx >= len, do: :error

  defp find_tag_end(bin, idx, len, nil) do
    case :binary.at(bin, idx) do
      q when q in [?", ?'] -> find_tag_end(bin, idx + 1, len, q)
      ?> ->
        prev = if idx > 0, do: :binary.at(bin, idx - 1), else: 0
        {:ok, idx, prev == ?/}

      _ -> find_tag_end(bin, idx + 1, len, nil)
    end
  end

  defp find_tag_end(bin, idx, len, quote) do
    if :binary.at(bin, idx) == quote do
      find_tag_end(bin, idx + 1, len, nil)
    else
      find_tag_end(bin, idx + 1, len, quote)
    end
  end

  defp split_tag(inner) do
    trimmed =
      inner
      |> String.trim()
      |> String.trim_trailing("/")
      |> String.trim()

    case String.split(trimmed, ~r/\s+/, parts: 2) do
      [name] -> {name, ""}
      [name, rest] -> {name, rest}
    end
  end

  defp extract_id_attr(""), do: nil

  defp extract_id_attr(attrs_str) do
    case Regex.run(~r/(?:^|\s)id\s*=\s*(?:"([^"]*)"|'([^']*)')/, attrs_str) do
      [_, dq] -> dq
      [_, "", sq] -> sq
      _ -> nil
    end
  end

  defp leading_indent(xml, lt) do
    prefix = binary_part(xml, 0, lt)

    case :binary.matches(prefix, "\n") do
      [] ->
        "  "

      matches ->
        {last_nl, 1} = List.last(matches)
        line_start = binary_part(prefix, last_nl + 1, byte_size(prefix) - last_nl - 1)

        if Regex.match?(~r/^[ \t]*$/, line_start) do
          line_start
        else
          "  "
        end
    end
  end

  defp trailing_indent(before) do
    case :binary.matches(before, "\n") do
      [] ->
        ""

      matches ->
        {last_nl, 1} = List.last(matches)
        tail = binary_part(before, last_nl + 1, byte_size(before) - last_nl - 1)
        if Regex.match?(~r/^[ \t]*$/, tail), do: tail, else: ""
    end
  end
end
