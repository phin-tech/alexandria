defmodule Alexandria.XML.Validator do
  @moduledoc """
  Hardened semantic XML validator for Alexandria Document v1.0.

  Security defenses applied BEFORE calling `:xmerl_scan`:
  - Rejects non-UTF-8, null bytes, empty input, and documents > 5 MiB.
  - Rejects any `<!DOCTYPE`, `<!ENTITY`, `<!ELEMENT`, `<!ATTLIST`, `<!NOTATION`
    or unexpected processing instruction outside comments/CDATA.
  - Rejects any non-predefined entity reference (prevents billion laughs / XXE).
  - Enforces max nesting depth (32) and max element count (25,000) in a linear
    pre-scan before building any DOM records.
  - Disables external resource fetching in `:xmerl_scan` via `:fetch_fun`.

  Validates strictly against `spec/schema/document-v1.xsd` and returns
  normalized AST v1.0 output via `Alexandria.XML.Normalizer`.
  """

  require Record

  Record.defrecordp(:xmlElement, Record.extract(:xmlElement, from_lib: "xmerl/include/xmerl.hrl"))
  Record.defrecordp(:xmlAttribute, Record.extract(:xmlAttribute, from_lib: "xmerl/include/xmerl.hrl"))
  Record.defrecordp(:xmlText, Record.extract(:xmlText, from_lib: "xmerl/include/xmerl.hrl"))

  alias Alexandria.XML.{NameGuard, Normalizer}

  @max_bytes 5 * 1024 * 1024
  @max_depth 32
  @max_nodes 25_000

  @id_regex ~r/^[A-Za-z_][A-Za-z0-9._-]*$/
  @lang_regex ~r/^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8})*$/
  @datetime_regex ~r/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/
  @predefined_entities MapSet.new(~w(amp lt gt quot apos))

  @block_names ~w(paragraph list comparison code figure table chart callout definition quote math section)
  @inline_names ~w(strong em inline-code inline-math link cite term)
  @status_values ~w(draft review published archived)
  @callout_kinds ~w(note tip warning caution important)
  @chart_types ~w(bar line area pie scatter)
  @diagram_formats ~w(ascii mermaid dot)
  @align_values ~w(left center right)
  @boolean_values ~w(true false 1 0)

  # Every element and attribute name in spec/schema/document-v1.xsd. Placement is
  # checked later; this set only bounds which names xmerl may turn into atoms.
  @schema_elements MapSet.new(~w(
    attribution author authors callout caption cell chart cite code column columns
    comparison created definition diagram document em figure heading inline-code
    inline-math item link list math meaning meta note paragraph plain point quote
    reference references row section series status strong subtitle summary table tag
    technical term title updated url year
  ))
  @schema_attributes MapSet.new(~w(
    align alt caption display filename format href id kind label lang language name
    ordered ref src title type unit value version
  ))

  @type validation_error :: %{
          code: String.t(),
          message: String.t(),
          path: String.t(),
          line: integer() | nil
        }

  @spec validate(binary()) ::
          {:ok,
           %{
             ast: map(),
             node_count: pos_integer(),
             content_sha256: String.t(),
             summary_text: String.t() | nil
           }}
          | {:error, [validation_error()]}
  def validate(xml) when is_binary(xml) do
    with :ok <- pre_scan_security(xml),
         {:ok, guarded} <- guard_names(xml),
         {:ok, root} <- parse_xml(guarded),
         [] <- validate_document(root) do
      {ast, node_count, summary_text} = Normalizer.normalize(root)
      sha = :crypto.hash(:sha256, xml) |> Base.encode16(case: :lower)

      {:ok,
       %{
         ast: ast,
         node_count: node_count,
         content_sha256: sha,
         summary_text: summary_text
       }}
    else
      {:error, errors} when is_list(errors) -> {:error, errors}
      errors when is_list(errors) -> {:error, errors}
    end
  end

  def validate(_), do: {:error, [err("invalid_input", "XML input must be a string", "/")]}

  # ---------------------------------------------------------------------------
  # Phase 1: Security pre-scan (before :xmerl ever touches the bytes)
  # ---------------------------------------------------------------------------

  defp pre_scan_security(xml) do
    cond do
      byte_size(xml) > @max_bytes ->
        {:error, [err("size_limit_exceeded", "XML exceeds maximum size of 5 MiB", "/")]}

      not String.valid?(xml) ->
        {:error, [err("invalid_encoding", "XML must be valid UTF-8", "/")]}

      String.contains?(xml, <<0>>) ->
        {:error, [err("null_byte", "XML must not contain null bytes", "/")]}

      String.trim(xml) == "" ->
        {:error, [err("empty_document", "XML document is empty", "/")]}

      true ->
        scan_raw_tokens(xml)
    end
  end

  # Linear scan over the raw UTF-8 binary checking declarations, entities,
  # nesting depth, and total element count without invoking :xmerl.
  defp scan_raw_tokens(xml) do
    # Strip optional UTF-8 BOM
    xml =
      case xml do
        <<"\xEF\xBB\xBF", rest::binary>> -> rest
        other -> other
      end

    case skip_leading_xml_decl(xml) do
      {:error, e} ->
        {:error, [e]}

      {:ok, body, start_line} ->
        scan_loop(body, start_line, 0, 0, 0)
    end
  end

  defp skip_leading_xml_decl(xml) do
    trimmed = String.trim_leading(xml)
    leading_newlines = count_newlines(xml) - count_newlines(trimmed)

    if String.starts_with?(trimmed, "<?xml") do
      case :binary.match(trimmed, "?>") do
        {pos, 2} ->
          decl = binary_part(trimmed, 0, pos + 2)
          rest = binary_part(trimmed, pos + 2, byte_size(trimmed) - pos - 2)
          {:ok, rest, 1 + leading_newlines + count_newlines(decl)}

        :nomatch ->
          {:error, err("malformed_xml", "Unterminated XML declaration", "/", 1 + leading_newlines)}
      end
    else
      {:ok, xml, 1}
    end
  end

  defp scan_loop(<<>>, _line, _depth, _max_depth_seen, _nodes), do: :ok

  defp scan_loop(<<"<!--", rest::binary>>, line, depth, max_d, nodes) do
    case :binary.match(rest, "-->") do
      {pos, 3} ->
        comment = binary_part(rest, 0, pos)
        after_c = binary_part(rest, pos + 3, byte_size(rest) - pos - 3)
        scan_loop(after_c, line + count_newlines(comment), depth, max_d, nodes)

      :nomatch ->
        {:error, [err("malformed_xml", "Unterminated XML comment", "/", line)]}
    end
  end

  defp scan_loop(<<"<![CDATA[", rest::binary>>, line, depth, max_d, nodes) do
    case :binary.match(rest, "]]>") do
      {pos, 3} ->
        cdata = binary_part(rest, 0, pos)
        after_c = binary_part(rest, pos + 3, byte_size(rest) - pos - 3)
        scan_loop(after_c, line + count_newlines(cdata), depth, max_d, nodes)

      :nomatch ->
        {:error, [err("malformed_xml", "Unterminated CDATA section", "/", line)]}
    end
  end

  defp scan_loop(<<"<!", rest::binary>>, line, _depth, _max_d, _nodes) do
    snippet = rest |> String.slice(0, 16) |> String.trim()

    {:error,
     [
       err(
         "forbidden_declaration",
         "DTD, ENTITY, and markup declarations are forbidden (found <!#{snippet})",
         "/",
         line
       )
     ]}
  end

  defp scan_loop(<<"<?", _rest::binary>>, line, _depth, _max_d, _nodes) do
    {:error, [err("forbidden_pi", "Processing instructions are not allowed in document body", "/", line)]}
  end

  defp scan_loop(<<"</", rest::binary>>, line, depth, max_d, nodes) do
    case :binary.match(rest, ">") do
      {pos, 1} ->
        tag = binary_part(rest, 0, pos)
        after_t = binary_part(rest, pos + 1, byte_size(rest) - pos - 1)
        new_depth = max(depth - 1, 0)
        scan_loop(after_t, line + count_newlines(tag), new_depth, max_d, nodes)

      :nomatch ->
        {:error, [err("malformed_xml", "Unterminated closing tag", "/", line)]}
    end
  end

  defp scan_loop(<<"<", rest::binary>>, line, depth, max_d, nodes) do
    case scan_start_tag(rest, line) do
      {:ok, self_closing?, tag_newlines, after_t} ->
        nodes = nodes + 1

        cond do
          nodes > @max_nodes ->
            {:error,
             [err("node_limit_exceeded", "XML exceeds maximum element count of #{@max_nodes}", "/", line)]}

          not self_closing? and depth + 1 > @max_depth ->
            {:error,
             [err("depth_limit_exceeded", "XML exceeds maximum nesting depth of #{@max_depth}", "/", line)]}

          self_closing? and depth + 1 > @max_depth ->
            {:error,
             [err("depth_limit_exceeded", "XML exceeds maximum nesting depth of #{@max_depth}", "/", line)]}

          true ->
            next_depth = if self_closing?, do: depth, else: depth + 1
            scan_loop(after_t, line + tag_newlines, next_depth, max(max_d, depth + 1), nodes)
        end

      {:error, e} ->
        {:error, [e]}
    end
  end

  defp scan_loop(<<"&", rest::binary>>, line, depth, max_d, nodes) do
    case check_entity_ref(rest, line) do
      {:ok, after_e} -> scan_loop(after_e, line, depth, max_d, nodes)
      {:error, e} -> {:error, [e]}
    end
  end

  defp scan_loop(<<"\n", rest::binary>>, line, depth, max_d, nodes) do
    scan_loop(rest, line + 1, depth, max_d, nodes)
  end

  defp scan_loop(<<_byte, rest::binary>>, line, depth, max_d, nodes) do
    scan_loop(rest, line, depth, max_d, nodes)
  end

  defp scan_start_tag(bin, line), do: scan_start_tag(bin, line, nil, false, 0)

  defp scan_start_tag(<<>>, line, _quote, _prev_slash, _nl) do
    {:error, err("malformed_xml", "Unterminated start tag", "/", line)}
  end

  defp scan_start_tag(<<quote, rest::binary>>, line, quote, _prev_slash, nl)
       when quote in [?", ?'] do
    scan_start_tag(rest, line, nil, false, nl)
  end

  defp scan_start_tag(<<quote, rest::binary>>, line, nil, _prev_slash, nl)
       when quote in [?", ?'] do
    scan_start_tag(rest, line, quote, false, nl)
  end

  defp scan_start_tag(<<"&", rest::binary>>, line, quote, _prev_slash, nl)
       when quote in [?", ?'] do
    case check_entity_ref(rest, line + nl) do
      {:ok, after_e} -> scan_start_tag(after_e, line, quote, false, nl)
      {:error, e} -> {:error, e}
    end
  end

  defp scan_start_tag(<<">", rest::binary>>, _line, nil, prev_slash, nl) do
    {:ok, prev_slash, nl, rest}
  end

  defp scan_start_tag(<<"/", rest::binary>>, line, nil, _prev_slash, nl) do
    scan_start_tag(rest, line, nil, true, nl)
  end

  defp scan_start_tag(<<"\n", rest::binary>>, line, quote, _prev_slash, nl) do
    scan_start_tag(rest, line, quote, false, nl + 1)
  end

  defp scan_start_tag(<<b, rest::binary>>, line, nil, prev_slash, nl) when b in [?\s, ?\t, ?\r] do
    scan_start_tag(rest, line, nil, prev_slash, nl)
  end

  defp scan_start_tag(<<_b, rest::binary>>, line, quote, _prev_slash, nl) do
    scan_start_tag(rest, line, quote, false, nl)
  end

  defp check_entity_ref(rest, line) do
    case :binary.match(rest, ";") do
      {pos, 1} when pos <= 32 ->
        name = binary_part(rest, 0, pos)
        after_e = binary_part(rest, pos + 1, byte_size(rest) - pos - 1)

        cond do
          MapSet.member?(@predefined_entities, name) ->
            {:ok, after_e}

          valid_numeric_entity?(name) ->
            {:ok, after_e}

          true ->
            {:error,
             err(
               "forbidden_entity",
               "Custom or external entity reference &#{name}; is not allowed",
               "/",
               line
             )}
        end

      _ ->
        {:error, err("malformed_xml", "Malformed entity reference", "/", line)}
    end
  end

  defp valid_numeric_entity?(<<"#x", hex::binary>>) when hex != "" do
    case Integer.parse(hex, 16) do
      {code, ""} -> valid_xml_codepoint?(code)
      _ -> false
    end
  end

  defp valid_numeric_entity?(<<"#", dec::binary>>) when dec != "" do
    case Integer.parse(dec, 10) do
      {code, ""} -> valid_xml_codepoint?(code)
      _ -> false
    end
  end

  defp valid_numeric_entity?(_), do: false

  defp valid_xml_codepoint?(code) do
    code in [0x9, 0xA, 0xD] or
      (code >= 0x20 and code <= 0xD7FF) or
      (code >= 0xE000 and code <= 0xFFFD) or
      (code >= 0x10000 and code <= 0x10FFFF)
  end

  defp count_newlines(bin), do: count_newlines(bin, 0)
  defp count_newlines(<<>>, acc), do: acc
  defp count_newlines(<<"\n", rest::binary>>, acc), do: count_newlines(rest, acc + 1)
  defp count_newlines(<<_, rest::binary>>, acc), do: count_newlines(rest, acc)

  defp guard_names(xml) do
    case NameGuard.reject_unknown(xml, @schema_elements, @schema_attributes) do
      {:ok, guarded} ->
        {:ok, guarded}

      {:error, {:element, name, line}} ->
        {:error, [err("unexpected_element", "Unknown element <#{String.slice(name, 0, 80)}>", "/", line)]}

      {:error, {:attribute, name, line}} ->
        {:error, [err("unknown_attribute", ~s(Unknown attribute "#{String.slice(name, 0, 80)}"), "/", line)]}

      {:error, {:malformed, line}} ->
        {:error, [err("malformed_xml", "Malformed XML markup", "/", line)]}
    end
  end

  # ---------------------------------------------------------------------------
  # Phase 2: Safe :xmerl parsing
  # ---------------------------------------------------------------------------

  defp parse_xml(xml) do
    xml =
      case xml do
        <<"\xEF\xBB\xBF", rest::binary>> -> rest
        other -> other
      end

    if String.valid?(xml) do
      try do
        # :xmerl_scan expects a list of raw UTF-8 bytes when parsing UTF-8 XML
        # (passing Unicode codepoints causes {:bad_character, 8212} on chars like —).
        byte_list = :binary.bin_to_list(xml)

        opts = [
          {:space, :preserve},
          {:quiet, true},
          {:fetch_fun, fn _uri, _state -> {:error, :external_entities_disabled} end}
        ]

        {doc_record, rest} = :xmerl_scan.string(byte_list, opts)
        rest_str = rest |> to_string() |> String.trim()

        if rest_str != "" do
          {:error, [err("malformed_xml", "Unexpected trailing content after root element", "/")]}
        else
          {:ok, convert_node(doc_record)}
        end
      catch
        :exit, {:fatal, {reason, _file, {:line, line}, _col}} ->
          {:error, [err("malformed_xml", format_xmerl_reason(reason), "/", line)]}

        :exit, {:fatal, {reason, _file, line, _col}} ->
          {:error, [err("malformed_xml", format_xmerl_reason(reason), "/", line)]}

        :exit, reason ->
          {:error, [err("malformed_xml", format_xmerl_reason(reason), "/")]}

        kind, reason ->
          {:error, [err("malformed_xml", "#{kind}: #{inspect(reason)}", "/")]}
      end
    else
      {:error, [err("invalid_encoding", "XML could not be decoded as UTF-8", "/")]}
    end
  end

  defp format_xmerl_reason(reason) when is_atom(reason), do: "Malformed XML: #{reason}"
  defp format_xmerl_reason(reason), do: "Malformed XML: #{inspect(reason)}"

  defp convert_node(rec) when Record.is_record(rec, :xmlElement) do
    name = rec |> xmlElement(:name) |> Atom.to_string()
    line = line_from_pos(xmlElement(rec, :pos))

    attrs =
      rec
      |> xmlElement(:attributes)
      |> Enum.map(fn attr ->
        {Atom.to_string(xmlAttribute(attr, :name)), to_string(xmlAttribute(attr, :value))}
      end)

    children =
      rec
      |> xmlElement(:content)
      |> Enum.flat_map(fn
        child when Record.is_record(child, :xmlElement) -> [convert_node(child)]
        child when Record.is_record(child, :xmlText) ->
          text = to_string(xmlText(child, :value))
          [{:text, text, line_from_pos(xmlText(child, :pos))}]
        _ -> []
      end)

    {:element, name, attrs, children, line}
  end

  defp line_from_pos({_file, line}) when is_integer(line), do: line
  defp line_from_pos(line) when is_integer(line), do: line
  defp line_from_pos(_), do: nil

  # ---------------------------------------------------------------------------
  # Phase 3: Schema validation against spec/schema/document-v1.xsd
  # ---------------------------------------------------------------------------

  defp validate_document({:element, name, _attrs, _children, line}) when name != "document" do
    [err("invalid_root", "Root element must be <document>, got <#{name}>", "/", line)]
  end

  defp validate_document({:element, "document", attrs, children, line} = root) do
    errors = []
    errors = errors ++ check_allowed_attrs(attrs, ~w(version id lang), "/document", line)

    attr_map = Map.new(attrs)

    errors =
      case Map.get(attr_map, "version") do
        "1.0" -> errors
        nil -> errors ++ [err("missing_attribute", ~s(<document> requires version="1.0"), "/document", line)]
        other -> errors ++ [err("invalid_attribute", ~s(Unsupported document version "#{other}"; expected "1.0"), "/document", line)]
      end

    errors = errors ++ check_optional_id(attr_map, "/document", line)

    errors =
      case Map.get(attr_map, "lang") do
        nil -> errors
        lang ->
          if Regex.match?(@lang_regex, lang) do
            errors
          else
            errors ++ [err("invalid_attribute", ~s(Invalid lang attribute "#{lang}"), "/document", line)]
          end
      end

    errors = errors ++ reject_non_ws_text(children, "/document")

    elems = element_children(children)

    {errors, rest} = expect_exact_one(elems, "title", "/document", line, errors)
    {errors, rest} = validate_title_or_text(elems, "title", "/document", errors) |> keep_rest(rest)
    {errors, rest} = expect_optional_one(rest, "subtitle", "/document", errors, &validate_text_only/2)
    {errors, rest} = expect_optional_one(rest, "summary", "/document", errors, &validate_inline_element/2)
    {errors, rest} = expect_optional_one(rest, "meta", "/document", errors, &validate_meta/2)
    {errors, rest} = expect_one_or_more(rest, "section", "/document", line, errors, &validate_section/2)
    {errors, rest} = expect_optional_one(rest, "references", "/document", errors, &validate_references/2)

    errors =
      case rest do
        [] -> errors
        [{:element, extra, _, _, eline} | _] ->
          errors ++ [err("unexpected_element", "Unexpected element <#{extra}> in <document>", "/document/#{extra}", eline)]
      end

    errors ++ check_duplicate_ids(root)
  end

  defp keep_rest(errs, rest), do: {errs, rest}

  defp validate_title_or_text(elems, name, path, errors) do
    case Enum.find(elems, &elem_named?(&1, name)) do
      nil -> errors
      el -> errors ++ validate_text_only(el, "#{path}/#{name}")
    end
  end

  defp validate_meta({:element, "meta", attrs, children, line}, path) do
    errors = check_allowed_attrs(attrs, [], path, line) ++ reject_non_ws_text(children, path)
    elems = element_children(children)

    {errors, rest} = expect_zero_or_more(elems, "author", path, errors, &validate_text_only/2)
    {errors, rest} = expect_zero_or_more(rest, "tag", path, errors, &validate_text_only/2)
    {errors, rest} = expect_optional_one(rest, "status", path, errors, &validate_status/2)
    {errors, rest} = expect_optional_one(rest, "created", path, errors, &validate_datetime/2)
    {errors, rest} = expect_optional_one(rest, "updated", path, errors, &validate_datetime/2)

    case rest do
      [] -> errors
      [{:element, extra, _, _, eline} | _] ->
        errors ++ [err("unexpected_element", "Unexpected element <#{extra}> in <meta>", "#{path}/#{extra}", eline)]
    end
  end

  defp validate_status({:element, "status", attrs, children, line} = el, path) do
    errors = validate_text_only(el, path)
    value = text_content(children) |> String.trim()

    if value in @status_values do
      errors
    else
      errors ++ [err("invalid_enum", ~s(Invalid status "#{value}"; expected one of #{Enum.join(@status_values, ", ")}), path, line)]
    end
    |> append_attr_check(attrs, [], path, line)
  end

  defp validate_datetime({:element, _, attrs, children, line} = el, path) do
    errors = validate_text_only(el, path)
    value = text_content(children) |> String.trim()

    errors =
      if Regex.match?(@datetime_regex, value) and valid_iso_datetime?(value) do
        errors
      else
        errors ++ [err("invalid_datetime", ~s(Invalid ISO-8601 dateTime "#{value}"), path, line)]
      end

    append_attr_check(errors, attrs, [], path, line)
  end

  defp valid_iso_datetime?(str) do
    case DateTime.from_iso8601(str) do
      {:ok, _, _} -> true
      _ -> false
    end
  end

  defp validate_section({:element, "section", attrs, children, line}, path) do
    am = Map.new(attrs)
    errors =
      check_allowed_attrs(attrs, ~w(id), path, line) ++
        check_optional_id(am, path, line) ++
        reject_non_ws_text(children, path)

    elems = element_children(children)
    {errors, rest} = expect_exact_one(elems, "heading", path, line, errors)

    errors =
      case Enum.find(elems, &elem_named?(&1, "heading")) do
        nil -> errors
        h -> errors ++ validate_text_only(h, "#{path}/heading")
      end

    rest
    |> Enum.with_index(1)
    |> Enum.reduce(errors, fn {{:element, name, _, _, eline} = child, idx}, acc ->
      cpath = "#{path}/#{name}[#{idx}]"

      if name in @block_names do
        acc ++ validate_block(child, cpath)
      else
        acc ++ [err("unexpected_element", "Element <#{name}> is not allowed inside <section>", cpath, eline)]
      end
    end)
  end

  defp validate_block({:element, "section", _, _, _} = el, path), do: validate_section(el, path)

  defp validate_block({:element, "paragraph", _, _, _} = el, path),
    do: validate_inline_element(el, path)

  defp validate_block({:element, "list", attrs, children, line}, path) do
    am = Map.new(attrs)

    errors =
      check_allowed_attrs(attrs, ~w(id ordered), path, line) ++
        check_optional_id(am, path, line) ++
        check_optional_enum(am, "ordered", @boolean_values, path, line) ++
        reject_non_ws_text(children, path)

    elems = element_children(children)
    {errors, rest} = expect_one_or_more(elems, "item", path, line, errors, &validate_inline_element/2)
    errors ++ unexpected_children(rest, path, "list")
  end

  defp validate_block({:element, "comparison", attrs, children, line}, path) do
    am = Map.new(attrs)

    errors =
      check_allowed_attrs(attrs, ~w(id label), path, line) ++
        check_optional_id(am, path, line) ++
        reject_non_ws_text(children, path)

    elems = element_children(children)
    {errors, rest} = expect_required_one(elems, "plain", path, line, errors, &validate_inline_element/2)
    {errors, rest} = expect_required_one(rest, "technical", path, line, errors, &validate_inline_element/2)
    errors ++ unexpected_children(rest, path, "comparison")
  end

  defp validate_block({:element, "code", attrs, children, line}, path) do
    am = Map.new(attrs)

    check_allowed_attrs(attrs, ~w(id language filename caption), path, line) ++
      check_optional_id(am, path, line) ++
      reject_element_children(children, path)
  end

  defp validate_block({:element, "figure", attrs, children, line}, path) do
    am = Map.new(attrs)

    errors =
      check_allowed_attrs(attrs, ~w(id src alt), path, line) ++
        check_optional_id(am, path, line) ++
        check_required_attr(am, "alt", path, line) ++
        check_optional_asset_src(am, path, line) ++
        reject_non_ws_text(children, path)

    elems = element_children(children)
    {errors, _seen} = validate_figure_children(elems, path, errors, MapSet.new())
    errors
  end

  defp validate_block({:element, "table", attrs, children, line}, path) do
    am = Map.new(attrs)

    errors =
      check_allowed_attrs(attrs, ~w(id), path, line) ++
        check_optional_id(am, path, line) ++
        reject_non_ws_text(children, path)

    elems = element_children(children)
    {errors, rest} = expect_optional_one(elems, "caption", path, errors, &validate_text_only/2)
    {errors, rest} = expect_required_one(rest, "columns", path, line, errors, &validate_columns/2)
    {errors, rest} = expect_zero_or_more(rest, "row", path, errors, &validate_row/2)
    errors ++ unexpected_children(rest, path, "table")
  end

  defp validate_block({:element, "chart", attrs, children, line}, path) do
    am = Map.new(attrs)

    errors =
      check_allowed_attrs(attrs, ~w(id type unit), path, line) ++
        check_optional_id(am, path, line) ++
        check_required_enum(am, "type", @chart_types, path, line) ++
        reject_non_ws_text(children, path)

    elems = element_children(children)
    {errors, rest} = expect_optional_one(elems, "title", path, errors, &validate_text_only/2)
    {errors, rest} = expect_optional_one(rest, "caption", path, errors, &validate_text_only/2)
    {errors, rest} = expect_one_or_more(rest, "series", path, line, errors, &validate_series/2)
    errors ++ unexpected_children(rest, path, "chart")
  end

  defp validate_block({:element, "callout", attrs, children, line}, path) do
    am = Map.new(attrs)

    errors =
      check_allowed_attrs(attrs, ~w(id kind), path, line) ++
        check_optional_id(am, path, line) ++
        check_required_enum(am, "kind", @callout_kinds, path, line) ++
        reject_non_ws_text(children, path)

    elems = element_children(children)
    {errors, rest} = expect_optional_one(elems, "title", path, errors, &validate_text_only/2)
    {errors, rest} = expect_one_or_more(rest, "paragraph", path, line, errors, &validate_inline_element/2)
    errors ++ unexpected_children(rest, path, "callout")
  end

  defp validate_block({:element, "definition", attrs, children, line}, path) do
    am = Map.new(attrs)

    errors =
      check_allowed_attrs(attrs, ~w(id), path, line) ++
        check_optional_id(am, path, line) ++
        reject_non_ws_text(children, path)

    elems = element_children(children)
    {errors, rest} = expect_required_one(elems, "term", path, line, errors, &validate_text_only/2)
    {errors, rest} = expect_required_one(rest, "meaning", path, line, errors, &validate_inline_element/2)
    errors ++ unexpected_children(rest, path, "definition")
  end

  defp validate_block({:element, "quote", attrs, children, line}, path) do
    am = Map.new(attrs)

    errors =
      check_allowed_attrs(attrs, ~w(id), path, line) ++
        check_optional_id(am, path, line) ++
        reject_non_ws_text(children, path)

    elems = element_children(children)
    {errors, rest} = expect_one_or_more(elems, "paragraph", path, line, errors, &validate_inline_element/2)
    {errors, rest} = expect_optional_one(rest, "attribution", path, errors, &validate_text_only/2)
    errors ++ unexpected_children(rest, path, "quote")
  end

  defp validate_block({:element, "math", attrs, children, line}, path) do
    am = Map.new(attrs)

    check_allowed_attrs(attrs, ~w(id caption display), path, line) ++
      check_optional_id(am, path, line) ++
      check_optional_enum(am, "display", ~w(block inline), path, line) ++
      reject_element_children(children, path)
  end

  defp validate_figure_children(elems, path, errors, seen) do
    Enum.reduce(elems, {errors, seen}, fn {:element, name, _, _, line} = el, {acc_e, acc_s} ->
      cond do
        name in ["caption", "diagram"] and MapSet.member?(acc_s, name) ->
          {acc_e ++ [err("duplicate_element", "Duplicate <#{name}> in <figure> (at most one allowed)", "#{path}/#{name}", line)],
           acc_s}

        name == "caption" ->
          {acc_e ++ validate_inline_element(el, "#{path}/caption"), MapSet.put(acc_s, "caption")}

        name == "diagram" ->
          {acc_e ++ validate_diagram(el, "#{path}/diagram"), MapSet.put(acc_s, "diagram")}

        true ->
          {acc_e ++ [err("unexpected_element", "Unexpected element <#{name}> in <figure>", "#{path}/#{name}", line)],
           acc_s}
      end
    end)
  end

  defp validate_diagram({:element, "diagram", attrs, children, line}, path) do
    am = Map.new(attrs)

    check_allowed_attrs(attrs, ~w(format), path, line) ++
      check_required_enum(am, "format", @diagram_formats, path, line) ++
      reject_element_children(children, path)
  end

  defp validate_columns({:element, "columns", attrs, children, line}, path) do
    errors = check_allowed_attrs(attrs, [], path, line) ++ reject_non_ws_text(children, path)
    elems = element_children(children)
    {errors, rest} = expect_one_or_more(elems, "column", path, line, errors, &validate_column/2)
    errors ++ unexpected_children(rest, path, "columns")
  end

  defp validate_column({:element, "column", attrs, children, line}, path) do
    am = Map.new(attrs)

    check_allowed_attrs(attrs, ~w(align), path, line) ++
      check_optional_enum(am, "align", @align_values, path, line) ++
      reject_element_children(children, path)
  end

  defp validate_row({:element, "row", attrs, children, line}, path) do
    errors = check_allowed_attrs(attrs, [], path, line) ++ reject_non_ws_text(children, path)
    elems = element_children(children)
    {errors, rest} = expect_one_or_more(elems, "cell", path, line, errors, &validate_inline_element/2)
    errors ++ unexpected_children(rest, path, "row")
  end

  defp validate_series({:element, "series", attrs, children, line}, path) do
    am = Map.new(attrs)

    errors =
      check_allowed_attrs(attrs, ~w(name), path, line) ++
        check_required_attr(am, "name", path, line) ++
        reject_non_ws_text(children, path)

    elems = element_children(children)
    {errors, rest} = expect_one_or_more(elems, "point", path, line, errors, &validate_point/2)
    errors ++ unexpected_children(rest, path, "series")
  end

  defp validate_point({:element, "point", attrs, children, line}, path) do
    am = Map.new(attrs)

    value_errors =
      case Map.get(am, "value") do
        nil ->
          [err("missing_attribute", ~s(<point> requires attribute "value"), path, line)]

        raw ->
          if valid_finite_float?(raw) do
            []
          else
            [err("invalid_number", ~s(Point value "#{raw}" must be a finite number), path, line)]
          end
      end

    check_allowed_attrs(attrs, ~w(label value), path, line) ++
      check_required_attr(am, "label", path, line) ++
      value_errors ++
      reject_element_children(children, path)
  end

  defp validate_references({:element, "references", attrs, children, line}, path) do
    am = Map.new(attrs)

    errors =
      check_allowed_attrs(attrs, ~w(id), path, line) ++
        check_optional_id(am, path, line) ++
        reject_non_ws_text(children, path)

    elems = element_children(children)
    {errors, rest} = expect_one_or_more(elems, "reference", path, line, errors, &validate_reference/2)
    errors ++ unexpected_children(rest, path, "references")
  end

  defp validate_reference({:element, "reference", attrs, children, line}, path) do
    am = Map.new(attrs)

    errors =
      check_allowed_attrs(attrs, ~w(id), path, line) ++
        check_required_id(am, path, line) ++
        reject_non_ws_text(children, path)

    elems = element_children(children)
    {errors, rest} = expect_required_one(elems, "title", path, line, errors, &validate_text_only/2)
    {errors, rest} = expect_optional_one(rest, "authors", path, errors, &validate_text_only/2)
    {errors, rest} = expect_optional_one(rest, "url", path, errors, &validate_reference_url/2)
    {errors, rest} = expect_optional_one(rest, "year", path, errors, &validate_text_only/2)
    {errors, rest} = expect_optional_one(rest, "note", path, errors, &validate_text_only/2)
    errors ++ unexpected_children(rest, path, "reference")
  end

  defp validate_reference_url({:element, "url", attrs, children, line} = el, path) do
    errors = validate_text_only(el, path) ++ check_allowed_attrs(attrs, [], path, line)
    url = text_content(children) |> String.trim()

    if safe_url?(url) do
      errors
    else
      errors ++ [err("unsafe_url", ~s(Unsafe or invalid reference URL "#{url}"), path, line)]
    end
  end

  defp validate_inline_element({:element, name, attrs, children, line}, path) do
    am = Map.new(attrs)

    errors =
      check_allowed_attrs(attrs, ~w(id), path, line) ++
        check_optional_id(am, path, line)

    validate_inline_children(children, name, path, errors)
  end

  defp validate_inline_children(children, parent_name, path, errors) do
    Enum.reduce(children, errors, fn
      {:text, _, _}, acc ->
        acc

      {:element, child_name, c_attrs, c_children, c_line} = child, acc ->
        cpath = "#{path}/#{child_name}"

        cond do
          child_name in ["strong", "em"] ->
            acc ++ validate_inline_element(child, cpath)

          child_name == "inline-code" ->
            acc ++
              check_allowed_attrs(c_attrs, [], cpath, c_line) ++
              reject_element_children(c_children, cpath)

          child_name == "inline-math" ->
            acc ++
              check_allowed_attrs(c_attrs, [], cpath, c_line) ++
              reject_element_children(c_children, cpath)

          child_name == "link" ->
            cam = Map.new(c_attrs)

            href_errors =
              case Map.get(cam, "href") do
                nil ->
                  [err("missing_attribute", ~s(<link> requires attribute "href"), cpath, c_line)]

                href ->
                  if safe_url?(href) do
                    []
                  else
                    [err("unsafe_url", ~s(Unsafe link href "#{href}"; only https:, http:, mailto:, and # are allowed), cpath, c_line)]
                  end
              end

            acc ++
              check_allowed_attrs(c_attrs, ~w(href title), cpath, c_line) ++
              href_errors ++
              reject_element_children(c_children, cpath)

          child_name == "cite" ->
            cam = Map.new(c_attrs)

            acc ++
              check_allowed_attrs(c_attrs, ~w(ref), cpath, c_line) ++
              check_required_attr(cam, "ref", cpath, c_line) ++
              reject_element_children(c_children, cpath)

          child_name == "term" ->
            acc ++
              check_allowed_attrs(c_attrs, ~w(ref), cpath, c_line) ++
              reject_element_children(c_children, cpath)

          true ->
            acc ++
              [
                err(
                  "unexpected_element",
                  "Element <#{child_name}> is not allowed inside <#{parent_name}> (allowed: #{Enum.join(@inline_names, ", ")})",
                  cpath,
                  c_line
                )
              ]
        end
    end)
  end

  defp validate_text_only({:element, _, attrs, children, line}, path) do
    check_allowed_attrs(attrs, [], path, line) ++ reject_element_children(children, path)
  end

  # ---------------------------------------------------------------------------
  # Security helpers for URLs, asset paths, numbers, and IDs
  # ---------------------------------------------------------------------------

  @doc """
  Checks that a URL uses an explicitly safe scheme (`https:`, `http:`, `mailto:`, or `#fragment`).
  """
  def safe_url?(url) when is_binary(url) do
    trimmed = String.trim(url)

    cond do
      trimmed == "" ->
        false

      String.contains?(trimmed, <<0>>) or Regex.match?(~r/[\x00-\x1F\x7F]/, trimmed) ->
        false

      String.starts_with?(trimmed, "#") ->
        true

      String.starts_with?(trimmed, "//") ->
        false

      true ->
        case URI.parse(trimmed) do
          %URI{scheme: scheme} when scheme in ["https", "http"] ->
            uri = URI.parse(trimmed)
            is_binary(uri.host) and uri.host != ""

          %URI{scheme: "mailto", path: path} when is_binary(path) and path != "" ->
            true

          _ ->
            false
        end
    end
  end

  def safe_url?(_), do: false

  @doc """
  Checks that a relative asset path contains no scheme, no leading slash,
  no backslashes, no null bytes, and no `..` traversal segments.
  """
  def safe_asset_path?(path) when is_binary(path) do
    cond do
      path == "" ->
        false

      String.contains?(path, <<0>>) or Regex.match?(~r/[\x00-\x1F\x7F]/, path) ->
        false

      String.starts_with?(path, "/") or String.starts_with?(path, "\\") ->
        false

      String.contains?(path, "\\") ->
        false

      has_uri_scheme?(path) ->
        false

      Enum.any?(String.split(path, "/"), fn seg -> seg in ["..", "", "."] end) ->
        false

      true ->
        true
    end
  end

  def safe_asset_path?(_), do: false

  defp has_uri_scheme?(path) do
    case String.split(path, "/", parts: 2) do
      [first | _] -> String.contains?(first, ":")
      _ -> false
    end
  end

  defp valid_finite_float?(raw) when is_binary(raw) do
    trimmed = String.trim(raw)

    cond do
      trimmed == "" ->
        false

      String.downcase(trimmed) in ["nan", "inf", "+inf", "-inf", "infinity", "+infinity", "-infinity"] ->
        false

      true ->
        case Float.parse(trimmed) do
          {num, ""} -> is_float(num) and num == num and abs(num) < 1.0e308
          _ -> false
        end
    end
  rescue
    _ -> false
  end

  # ---------------------------------------------------------------------------
  # Sequence & attribute helpers
  # ---------------------------------------------------------------------------

  defp expect_exact_one(elems, name, path, parent_line, errors) do
    case elems do
      [{:element, ^name, _, _, _} | rest] ->
        {errors, rest}

      _ ->
        {errors ++ [err("missing_element", "Expected <#{name}> at #{path}", "#{path}/#{name}", parent_line)],
         elems}
    end
  end

  defp expect_required_one(elems, name, path, parent_line, errors, validator) do
    case elems do
      [{:element, ^name, _, _, _} = el | rest] ->
        {errors ++ validator.(el, "#{path}/#{name}"), rest}

      _ ->
        {errors ++ [err("missing_element", "Expected <#{name}> at #{path}", "#{path}/#{name}", parent_line)],
         elems}
    end
  end

  defp expect_optional_one(elems, name, path, errors, validator) do
    case elems do
      [{:element, ^name, _, _, _} = el | rest] ->
        {errors ++ validator.(el, "#{path}/#{name}"), rest}

      _ ->
        {errors, elems}
    end
  end

  defp expect_zero_or_more(elems, name, path, errors, validator),
    do: take_many(elems, name, path, errors, validator, 1)

  defp expect_one_or_more(elems, name, path, parent_line, errors, validator) do
    case elems do
      [{:element, ^name, _, _, _} | _] ->
        take_many(elems, name, path, errors, validator, 1)

      _ ->
        {errors ++ [err("missing_element", "Expected at least one <#{name}> at #{path}", "#{path}/#{name}", parent_line)],
         elems}
    end
  end

  defp take_many([{:element, name, _, _, _} = el | rest], name, path, errors, validator, idx) do
    new_errors = errors ++ validator.(el, "#{path}/#{name}[#{idx}]")
    take_many(rest, name, path, new_errors, validator, idx + 1)
  end

  defp take_many(rest, _name, _path, errors, _validator, _idx), do: {errors, rest}

  defp unexpected_children([], _path, _parent), do: []

  defp unexpected_children([{:element, name, _, _, line} | _], path, parent) do
    [err("unexpected_element", "Unexpected element <#{name}> in <#{parent}>", "#{path}/#{name}", line)]
  end

  defp check_allowed_attrs(attrs, allowed, path, line) do
    Enum.flat_map(attrs, fn {name, _val} ->
      if name in allowed do
        []
      else
        [err("unknown_attribute", ~s(Unknown attribute "#{name}"), path, line)]
      end
    end)
  end

  defp append_attr_check(errors, attrs, allowed, path, line) do
    errors ++ check_allowed_attrs(attrs, allowed, path, line)
  end

  defp check_required_attr(attr_map, name, path, line) do
    case Map.get(attr_map, name) do
      val when is_binary(val) and val != "" -> []
      _ -> [err("missing_attribute", ~s(Required attribute "#{name}" is missing or empty), path, line)]
    end
  end

  defp check_optional_id(attr_map, path, line) do
    case Map.get(attr_map, "id") do
      nil -> []
      id -> validate_id_syntax(id, path, line)
    end
  end

  defp check_required_id(attr_map, path, line) do
    case Map.get(attr_map, "id") do
      nil -> [err("missing_attribute", ~s(Required attribute "id" is missing), path, line)]
      id -> validate_id_syntax(id, path, line)
    end
  end

  defp validate_id_syntax(id, path, line) do
    if Regex.match?(@id_regex, id) do
      []
    else
      [err("invalid_id", ~s(Invalid XML ID "#{id}"), path, line)]
    end
  end

  defp check_optional_enum(attr_map, name, allowed, path, line) do
    case Map.get(attr_map, name) do
      nil -> []
      val ->
        if val in allowed do
          []
        else
          [err("invalid_enum", ~s(Invalid value "#{val}" for attribute "#{name}"; expected one of #{Enum.join(allowed, ", ")}), path, line)]
        end
    end
  end

  defp check_required_enum(attr_map, name, allowed, path, line) do
    case Map.get(attr_map, name) do
      nil ->
        [err("missing_attribute", ~s(Required attribute "#{name}" is missing), path, line)]

      val ->
        if val in allowed do
          []
        else
          [err("invalid_enum", ~s(Invalid value "#{val}" for attribute "#{name}"; expected one of #{Enum.join(allowed, ", ")}), path, line)]
        end
    end
  end

  defp check_optional_asset_src(attr_map, path, line) do
    case Map.get(attr_map, "src") do
      nil ->
        []

      src ->
        if safe_asset_path?(src) do
          []
        else
          [err("unsafe_asset_path", ~s(Unsafe figure src "#{src}"; must be a relative path with no "..", leading "/", or scheme), path, line)]
        end
    end
  end

  defp reject_element_children(children, path) do
    Enum.flat_map(children, fn
      {:element, name, _, _, line} ->
        [err("unexpected_element", "Element <#{name}> is not allowed here (text only)", "#{path}/#{name}", line)]

      _ ->
        []
    end)
  end

  defp reject_non_ws_text(children, path) do
    Enum.flat_map(children, fn
      {:text, t, line} ->
        if String.trim(t) == "" do
          []
        else
          [err("unexpected_text", "Unexpected text content in #{path}", path, line)]
        end

      _ ->
        []
    end)
  end

  defp check_duplicate_ids(root) do
    {errors, _seen} = walk_ids(root, "/document", [], MapSet.new())
    errors
  end

  defp walk_ids({:element, _name, attrs, children, line}, path, errors, seen) do
    {errors, seen} =
      case List.keyfind(attrs, "id", 0) do
        {"id", id} when is_binary(id) and id != "" ->
          if MapSet.member?(seen, id) do
            {errors ++ [err("duplicate_id", ~s(Duplicate id "#{id}" in document), path, line)], seen}
          else
            {errors, MapSet.put(seen, id)}
          end

        _ ->
          {errors, seen}
      end

    Enum.reduce(children, {errors, seen}, fn
      {:element, child_name, _, _, _} = child, {acc_e, acc_s} ->
        walk_ids(child, "#{path}/#{child_name}", acc_e, acc_s)

      _, acc ->
        acc
    end)
  end

  defp element_children(children) do
    Enum.filter(children, fn
      {:element, _, _, _, _} -> true
      _ -> false
    end)
  end

  defp elem_named?({:element, name, _, _, _}, name), do: true
  defp elem_named?(_, _), do: false

  defp text_content(children) do
    children
    |> Enum.map(fn
      {:text, t, _} -> t
      _ -> ""
    end)
    |> IO.iodata_to_binary()
  end

  defp err(code, message, path, line \\ nil) do
    %{code: code, message: message, path: path, line: line}
  end
end
