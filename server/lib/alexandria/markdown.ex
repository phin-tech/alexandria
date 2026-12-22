defmodule Alexandria.Markdown do
  @moduledoc """
  Hardened CommonMark + GitHub Flavored Markdown (GFM) parser and normalizer
  that produces Alexandria AST v1.0 maps compatible with the Svelte 5 SSR
  renderer, LiveView reader, TipTap/Yjs editor, and inline annotation engine.

  Backed by `MDEx` (Rust `comrak`) with optional YAML frontmatter parsed via
  `YamlElixir`. Raw HTML blocks and inline HTML are stripped (zero author JS),
  URLs are strictly allowlisted (`https:`, `http:`, `mailto:`, `#fragment`),
  and input size/encoding/depth/node limits are enforced.
  """

  alias Alexandria.XML.Validator

  @max_bytes 5 * 1024 * 1024
  @max_section_depth 16
  @max_nodes 25_000
  @max_frontmatter_bytes 64 * 1024

  @lang_regex ~r/^[A-Za-z]{2,8}(-[A-Za-z0-9]{1,8})*$/
  @valid_statuses ~w(draft review published archived)
  @alert_kinds %{
    note: "note",
    tip: "tip",
    warning: "warning",
    caution: "caution",
    important: "important"
  }

  @mdex_opts [
    extension: [
      table: true,
      strikethrough: true,
      autolink: true,
      tasklist: true,
      alerts: true,
      footnotes: true,
      front_matter_delimiter: "---",
      tagfilter: true
    ],
    parse: [
      smart: false,
      relaxed_tasklist_matching: false
    ]
  ]

  @type validation_error :: %{
          code: String.t(),
          message: String.t(),
          path: String.t(),
          line: integer() | nil
        }

  @doc """
  Validates and normalizes a GFM/CommonMark document into `{:ok, result}` matching
  the shape returned by `Alexandria.XML.Validator.validate/1`, plus optional
  frontmatter metadata (`:slug`, `:frontmatter`).
  """
  @spec validate(binary(), keyword() | map()) ::
          {:ok,
           %{
             ast: map(),
             node_count: pos_integer(),
             content_sha256: String.t(),
             summary_text: String.t() | nil,
             slug: String.t() | nil,
             frontmatter: map()
           }}
          | {:error, [validation_error()]}
  def validate(markdown, opts \\ [])

  def validate(markdown, opts) when is_binary(markdown) do
    opts_map = to_opts_map(opts)

    with :ok <- check_input_limits(markdown),
         {:ok, %MDEx.Document{nodes: nodes}} <- parse_markdown(markdown),
         {:ok, frontmatter, body_nodes} <- extract_frontmatter(nodes),
         {:ok, result} <- build_ast(markdown, frontmatter, body_nodes, opts_map) do
      {:ok, result}
    end
  end

  def validate(_, _),
    do: {:error, [err("invalid_input", "Markdown input must be a string", "/")]}

  @doc """
  Renders an Alexandria AST v1.0 map into clean GitHub Flavored Markdown (GFM).
  Used by the `/md` artifact endpoints for non-Markdown documents (e.g. XML) or
  as a fallback when `source.md` is unavailable.
  """
  @spec from_ast(map()) :: String.t()
  def from_ast(ast) when is_map(ast) do
    meta = ast["meta"] || %{}
    frontmatter = build_frontmatter(ast, meta)
    title = blank_to_nil(ast["title"]) || "Untitled Document"
    subtitle = blank_to_nil(ast["subtitle"])

    summary_line =
      case ast["summary"] do
        list when is_list(list) and list != [] -> inlines_to_md(list)
        str when is_binary(str) -> blank_to_nil(str)
        _ -> nil
      end

    header_parts =
      [
        frontmatter,
        "# #{title}",
        if(subtitle, do: "*#{subtitle}*"),
        summary_line
      ]
      |> Enum.reject(&is_nil/1)

    section_parts =
      (ast["sections"] || [])
      |> Enum.map(&section_to_md(&1, 2))
      |> Enum.reject(&(&1 == ""))

    ref_parts = references_to_md(ast["references"] || [])

    parts = header_parts ++ section_parts ++ ref_parts
    Enum.join(parts, "\n\n") <> "\n"
  end

  @doc """
  Renders an AST as Markdown source that parses back to the same metadata.
  Unlike `from_ast/1`, the subtitle and summary go in the frontmatter, so
  publishing the result does not turn them into body paragraphs.
  """
  @spec to_source(map()) :: String.t()
  def to_source(ast) when is_map(ast) do
    summary =
      case ast["summary"] do
        list when is_list(list) and list != [] -> inlines_to_md(list)
        other -> other
      end

    ast
    |> Map.merge(%{"subtitle" => nil, "summary" => nil})
    |> Map.put("frontmatter_only", %{"subtitle" => ast["subtitle"], "summary" => summary})
    |> from_ast()
  end

  defp build_frontmatter(ast, meta) do
    extra = ast["frontmatter_only"] || %{}
    authors = List.wrap(meta["authors"]) |> Enum.reject(&is_nil/1)
    tags = List.wrap(meta["tags"]) |> Enum.reject(&is_nil/1)
    status = blank_to_nil(meta["status"])
    created = blank_to_nil(meta["created"])
    updated = blank_to_nil(meta["updated"])
    lang = blank_to_nil(ast["lang"])

    lines =
      []
      |> maybe_fm_scalar("subtitle", blank_to_nil(extra["subtitle"]))
      |> maybe_fm_scalar("summary", blank_to_nil(extra["summary"]))
      |> maybe_fm_scalar("lang", if(lang && lang != "en", do: lang))
      |> maybe_fm_list("authors", authors)
      |> maybe_fm_list("tags", tags)
      |> maybe_fm_scalar("status", status)
      |> maybe_fm_scalar("created", created)
      |> maybe_fm_scalar("updated", updated)

    case lines do
      [] -> nil
      _ -> "---\n" <> Enum.join(lines, "\n") <> "\n---"
    end
  end

  defp maybe_fm_scalar(lines, _key, nil), do: lines
  defp maybe_fm_scalar(lines, key, val), do: lines ++ ["#{key}: #{yaml_quote(val)}"]

  defp maybe_fm_list(lines, _key, []), do: lines
  defp maybe_fm_list(lines, key, list) do
    encoded = Enum.map_join(list, ", ", &yaml_quote/1)
    lines ++ ["#{key}: [#{encoded}]"]
  end

  defp yaml_quote(str) do
    s = to_string(str)
    if Regex.match?(~r/^[A-Za-z0-9._-]+$/, s) do
      s
    else
      escaped = s |> String.replace("\\", "\\\\") |> String.replace("\"", "\\\"")
      "\"#{escaped}\""
    end
  end

  defp section_to_md(%{"type" => "section"} = sec, level) do
    clamped = min(6, max(2, level))
    hashes = String.duplicate("#", clamped)
    heading = blank_to_nil(sec["heading"]) || "Section"

    children_md =
      (sec["children"] || [])
      |> Enum.map(&block_to_md(&1, clamped + 1))
      |> Enum.reject(&(&1 == ""))

    Enum.join(["#{hashes} #{heading}" | children_md], "\n\n")
  end

  defp block_to_md(%{"type" => "section"} = sec, level), do: section_to_md(sec, level)

  defp block_to_md(%{"type" => "paragraph", "children" => children}, _level) do
    inlines_to_md(children || [])
  end

  defp block_to_md(%{"type" => "list", "ordered" => ordered, "items" => items}, _level) do
    items
    |> List.wrap()
    |> Enum.with_index(1)
    |> Enum.map_join("\n", fn {item_inlines, idx} ->
      marker = if ordered, do: "#{idx}.", else: "-"
      "#{marker} #{inlines_to_md(item_inlines)}"
    end)
  end

  defp block_to_md(%{"type" => "comparison"} = cmp, _level) do
    label = blank_to_nil(cmp["label"])
    plain = inlines_to_md(cmp["plain"] || [])
    tech = inlines_to_md(cmp["technical"] || [])

    [
      if(label, do: "**#{label}**"),
      if(plain != "", do: "**Plain explanation:** #{plain}"),
      if(tech != "", do: "**Technical explanation:** #{tech}")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp block_to_md(%{"type" => "code"} = code, _level) do
    lang = blank_to_nil(code["language"]) || ""
    filename = blank_to_nil(code["filename"])
    caption = blank_to_nil(code["caption"])
    body = code["content"] || ""
    fence = code_fence(body)

    info =
      [lang, if(filename, do: "filename=#{filename}")]
      |> Enum.reject(&(is_nil(&1) or &1 == ""))
      |> Enum.join(" ")

    fenced = "#{fence}#{info}\n#{body}\n#{fence}"
    if caption, do: "*#{caption}*\n\n#{fenced}", else: fenced
  end

  defp block_to_md(%{"type" => "figure"} = fig, _level) do
    alt = fig["alt"] || ""
    caption_md = if is_list(fig["caption"]), do: inlines_to_md(fig["caption"]), else: nil
    caption_md = blank_to_nil(caption_md)

    cond do
      is_map(fig["diagram"]) ->
        format = fig["diagram"]["format"] || "ascii"
        content = fig["diagram"]["content"] || ""
        fence = code_fence(content)
        block = "#{fence}#{format}\n#{content}\n#{fence}"
        if caption_md, do: "#{block}\n\n*#{caption_md}*", else: block

      is_binary(fig["src"]) and fig["src"] != "" ->
        title_part = if caption_md, do: ~s( "#{String.replace(caption_md, "\"", "\\\"")}"), else: ""
        "![#{alt}](#{fig["src"]}#{title_part})"

      caption_md ->
        "*#{caption_md}*"

      true ->
        ""
    end
  end

  defp block_to_md(%{"type" => "table"} = tbl, _level) do
    cols = tbl["columns"] || []
    rows = tbl["rows"] || []
    caption = blank_to_nil(tbl["caption"])

    if cols == [] do
      ""
    else
      header = "| " <> Enum.map_join(cols, " | ", &escape_table_cell(&1["label"] || "")) <> " |"

      sep =
        "| " <>
          Enum.map_join(cols, " | ", fn col ->
            case col["align"] do
              "center" -> ":---:"
              "right" -> "---:"
              _ -> "---"
            end
          end) <> " |"

      body_lines =
        Enum.map(rows, fn cells ->
          "| " <>
            Enum.map_join(cells, " | ", fn cell ->
              cell |> inlines_to_md() |> escape_table_cell()
            end) <> " |"
        end)

      table_md = Enum.join([header, sep | body_lines], "\n")
      if caption, do: "*#{caption}*\n\n#{table_md}", else: table_md
    end
  end

  defp block_to_md(%{"type" => "chart"} = chart, _level) do
    title = blank_to_nil(chart["title"])
    unit = blank_to_nil(chart["unit"])
    caption = blank_to_nil(chart["caption"])
    series = chart["series"] || []

    labels =
      series
      |> Enum.flat_map(fn s -> Enum.map(s["points"] || [], & &1["label"]) end)
      |> Enum.uniq()

    header_unit = if unit, do: " (#{unit})", else: ""

    table_md =
      if series != [] and labels != [] do
        header = "| Label | " <> Enum.map_join(series, " | ", &"#{escape_table_cell(&1["name"] || "Value")}#{header_unit}") <> " |"
        sep = "| --- | " <> Enum.map_join(series, " | ", fn _ -> "---:" end) <> " |"

        rows =
          Enum.map(labels, fn label ->
            vals =
              Enum.map(series, fn s ->
                case Enum.find(s["points"] || [], &(&1["label"] == label)) do
                  %{"value" => v} -> to_string(v)
                  _ -> ""
                end
              end)

            "| #{escape_table_cell(to_string(label))} | #{Enum.join(vals, " | ")} |"
          end)

        Enum.join([header, sep | rows], "\n")
      else
        ""
      end

    [
      if(title, do: "**#{title}**"),
      if(table_md != "", do: table_md),
      if(caption, do: "*#{caption}*")
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n\n")
  end

  defp block_to_md(%{"type" => "callout"} = callout, _level) do
    kind = (callout["kind"] || "note") |> String.upcase()
    title = blank_to_nil(callout["title"])
    paragraphs = (callout["paragraphs"] || []) |> Enum.map(&inlines_to_md/1) |> Enum.reject(&(&1 == ""))

    body_lines =
      case {title, paragraphs} do
        {nil, ps} -> ps
        {t, ps} -> ["**#{t}**" | ps]
      end

    quoted =
      body_lines
      |> Enum.intersperse("")
      |> Enum.map_join("\n", fn
        "" -> ">"
        line -> "> #{line}"
      end)

    if quoted == "", do: "> [!#{kind}]", else: "> [!#{kind}]\n#{quoted}"
  end

  defp block_to_md(%{"type" => "definition"} = defn, _level) do
    term = blank_to_nil(defn["term"]) || ""
    meaning = inlines_to_md(defn["meaning"] || [])
    "**#{term}**: #{meaning}"
  end

  defp block_to_md(%{"type" => "quote"} = q, _level) do
    paragraphs = (q["paragraphs"] || []) |> Enum.map(&inlines_to_md/1) |> Enum.reject(&(&1 == ""))
    attribution = blank_to_nil(q["attribution"])

    lines =
      paragraphs
      |> Enum.intersperse("")
      |> then(fn ls ->
        if attribution, do: ls ++ ["", "— #{attribution}"], else: ls
      end)

    Enum.map_join(lines, "\n", fn
      "" -> ">"
      line -> "> #{line}"
    end)
  end

  defp block_to_md(_, _level), do: ""

  defp references_to_md([]), do: []

  defp references_to_md(refs) do
    lines =
      Enum.map(refs, fn ref ->
        id = footnote_label(ref["id"] || "ref")
        title = blank_to_nil(ref["title"]) || id
        authors = blank_to_nil(ref["authors"])
        year = blank_to_nil(ref["year"])
        url = blank_to_nil(ref["url"])
        note = blank_to_nil(ref["note"])

        title_part = if url, do: "[#{title}](#{url})", else: title
        meta = [authors, year] |> Enum.reject(&is_nil/1) |> Enum.join(", ")
        head = if meta != "", do: "#{title_part} (#{meta})", else: title_part

        full =
          cond do
            is_nil(note) -> head
            # The title the parser invents for a plain footnote; the note is all the author wrote.
            head == "Footnote #{id}" -> note
            true -> "#{head} — #{note}"
          end

        "[^#{id}]: #{full}"
      end)

    [Enum.join(lines, "\n")]
  end

  # The parser prefixes footnote ids with "fn-"; drop it so ids survive a round trip.
  defp footnote_label("fn-" <> label) when label != "", do: label
  defp footnote_label(id), do: id

  defp inlines_to_md(nodes) when is_list(nodes) do
    Enum.map_join(nodes, "", &inline_to_md/1)
  end

  defp inlines_to_md(_), do: ""

  defp inline_to_md(%{"type" => "text", "text" => text}), do: text || ""
  defp inline_to_md(%{"type" => "strong", "children" => ch}), do: "**#{inlines_to_md(ch)}**"
  defp inline_to_md(%{"type" => "em", "children" => ch}), do: "*#{inlines_to_md(ch)}*"
  defp inline_to_md(%{"type" => "strike", "children" => ch}), do: "~~#{inlines_to_md(ch)}~~"

  defp inline_to_md(%{"type" => "code", "text" => text}) do
    t = text || ""
    longest =
      Regex.scan(~r/`+/, t)
      |> Enum.map(fn [m] -> String.length(m) end)
      |> Enum.max(fn -> 0 end)

    delim = String.duplicate("`", longest + 1)
    if String.starts_with?(t, "`") or String.ends_with?(t, "`") do
      "#{delim} #{t} #{delim}"
    else
      "#{delim}#{t}#{delim}"
    end
  end

  defp inline_to_md(%{"type" => "link", "href" => href, "text" => text} = node) do
    title = blank_to_nil(node["title"])
    label = if is_binary(text) and text != "", do: text, else: href

    if safe_href?(href) do
      title_part = if title, do: ~s( "#{String.replace(title, "\"", "\\\"")}"), else: ""
      "[#{label}](#{href}#{title_part})"
    else
      label
    end
  end

  defp inline_to_md(%{"type" => "cite", "ref" => ref}), do: "[^#{footnote_label(ref)}]"
  defp inline_to_md(%{"type" => "term", "text" => text}), do: text || ""
  defp inline_to_md(_), do: ""

  defp code_fence(content) do
    longest =
      Regex.scan(~r/`{3,}/, content)
      |> Enum.map(fn [m] -> String.length(m) end)
      |> Enum.max(fn -> 2 end)

    String.duplicate("`", max(3, longest + 1))
  end

  defp escape_table_cell(text) do
    text
    |> to_string()
    |> String.replace("\n", " ")
    |> String.replace("|", "\\|")
  end

  # ---------------------------------------------------------------------------
  # Phase 1: Security & size limits
  # ---------------------------------------------------------------------------

  defp check_input_limits(md) do
    cond do
      byte_size(md) > @max_bytes ->
        {:error, [err("size_limit_exceeded", "Markdown exceeds maximum size of 5 MiB", "/")]}

      not String.valid?(md) ->
        {:error, [err("invalid_encoding", "Markdown must be valid UTF-8", "/")]}

      String.contains?(md, <<0>>) ->
        {:error, [err("null_byte", "Markdown must not contain null bytes", "/")]}

      String.trim(md) == "" ->
        {:error, [err("empty_document", "Markdown document is empty", "/")]}

      true ->
        :ok
    end
  end

  defp parse_markdown(md) do
    # Strip optional UTF-8 BOM
    clean =
      case md do
        <<"\xEF\xBB\xBF", rest::binary>> -> rest
        other -> other
      end

    case MDEx.parse_document(clean, @mdex_opts) do
      {:ok, doc} -> {:ok, doc}
      {:error, reason} -> {:error, [err("parse_error", "Failed to parse Markdown: #{inspect(reason)}", "/")]}
    end
  end

  # ---------------------------------------------------------------------------
  # Phase 2: Optional YAML frontmatter
  # ---------------------------------------------------------------------------

  defp extract_frontmatter([%MDEx.FrontMatter{literal: raw} | rest]) do
    body = strip_frontmatter_delimiters(raw)

    cond do
      byte_size(body) > @max_frontmatter_bytes ->
        {:error, [err("frontmatter_too_large", "YAML frontmatter exceeds 64 KiB limit", "/frontmatter", 1)]}

      String.trim(body) == "" ->
        {:ok, %{}, rest}

      true ->
        case safe_parse_yaml(body) do
          {:ok, map} when is_map(map) ->
            {:ok, normalize_frontmatter(map), rest}

          {:ok, _other} ->
            {:error, [err("invalid_frontmatter", "YAML frontmatter must be a key/value mapping", "/frontmatter", 1)]}

          {:error, message} ->
            {:error, [err("invalid_frontmatter", "Invalid YAML frontmatter: #{message}", "/frontmatter", 1)]}
        end
    end
  end

  defp extract_frontmatter(nodes), do: {:ok, %{}, nodes}

  defp strip_frontmatter_delimiters(raw) do
    raw
    |> String.trim_leading()
    |> String.replace_prefix("---", "")
    |> String.trim_trailing()
    |> String.replace_suffix("---", "")
    |> String.trim()
  end

  defp safe_parse_yaml(body) do
    case YamlElixir.read_from_string(body) do
      {:ok, data} -> {:ok, data}
      {:error, %{message: msg}} -> {:error, msg}
      {:error, reason} -> {:error, inspect(reason)}
    end
  rescue
    e -> {:error, Exception.message(e)}
  end

  defp normalize_frontmatter(map) do
    title = scalar_string(map["title"])
    subtitle = scalar_string(map["subtitle"])
    summary = scalar_string(map["summary"] || map["description"])
    slug = scalar_string(map["slug"])
    lang = normalize_lang(map["lang"])
    status = normalize_status(map["status"])
    authors = normalize_list(map["authors"] || map["author"])
    tags = normalize_list(map["tags"])
    created = normalize_datetime_string(map["created"] || map["date"])
    updated = normalize_datetime_string(map["updated"])

    %{
      "title" => title,
      "subtitle" => subtitle,
      "summary" => summary,
      "slug" => slug,
      "lang" => lang,
      "status" => status,
      "authors" => authors,
      "tags" => tags,
      "created" => created,
      "updated" => updated
    }
  end

  defp scalar_string(nil), do: nil
  defp scalar_string(v) when is_binary(v), do: blank_to_nil(v)
  defp scalar_string(v) when is_integer(v) or is_float(v) or is_boolean(v), do: to_string(v)
  defp scalar_string(_), do: nil

  defp normalize_lang(raw) do
    case scalar_string(raw) do
      nil -> "en"
      lang -> if Regex.match?(@lang_regex, lang), do: lang, else: "en"
    end
  end

  defp normalize_status(raw) do
    case scalar_string(raw) do
      nil -> nil
      s ->
        lower = String.downcase(s)
        if lower in @valid_statuses, do: lower, else: nil
    end
  end

  defp normalize_list(nil), do: []
  defp normalize_list(v) when is_binary(v) do
    v
    |> String.split(",")
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
  end

  defp normalize_list(list) when is_list(list) do
    list
    |> Enum.map(&scalar_string/1)
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
  end

  defp normalize_list(_), do: []

  defp normalize_datetime_string(nil), do: nil
  defp normalize_datetime_string(v) when is_binary(v), do: blank_to_nil(v)
  defp normalize_datetime_string(%Date{} = d), do: Date.to_iso8601(d)
  defp normalize_datetime_string(%DateTime{} = dt), do: DateTime.to_iso8601(dt)
  defp normalize_datetime_string(%NaiveDateTime{} = ndt), do: NaiveDateTime.to_iso8601(ndt)
  defp normalize_datetime_string(_), do: nil

  # ---------------------------------------------------------------------------
  # Phase 3: Build Alexandria AST v1.0 from MDEx nodes
  # ---------------------------------------------------------------------------

  defp build_ast(markdown, fm, nodes, opts) do
    {footnote_defs, content_nodes} =
      Enum.split_with(nodes, &match?(%MDEx.FootnoteDefinition{}, &1))

    {leading_h1_title, remaining_nodes} = consume_leading_h1(content_nodes, fm["title"])

    explicit_title = blank_to_nil(opts["title"])
    explicit_subtitle = blank_to_nil(opts["subtitle"])
    explicit_summary = blank_to_nil(opts["summary"])
    explicit_tags = normalize_list(opts["tags"])
    explicit_authors = normalize_list(opts["authors"])
    explicit_status = normalize_status(opts["status"])
    explicit_slug = blank_to_nil(opts["slug"])

    title =
      explicit_title ||
        fm["title"] ||
        leading_h1_title ||
        explicit_slug ||
        fm["slug"] ||
        "Untitled Document"

    subtitle = explicit_subtitle || fm["subtitle"]
    summary_text = explicit_summary || fm["summary"]
    summary = if summary_text, do: [%{"type" => "text", "text" => summary_text}], else: nil
    tags = if explicit_tags != [], do: explicit_tags, else: fm["tags"] || []
    authors = if explicit_authors != [], do: explicit_authors, else: fm["authors"] || []
    status = explicit_status || fm["status"] || "published"
    lang = fm["lang"] || "en"
    slug = explicit_slug || fm["slug"]

    state = %{
      used_ids: MapSet.new(),
      counters: %{},
      node_count: 1
    }

    {sections, state} = build_sections(remaining_nodes, state)
    {sections, state} = ensure_non_empty_sections(sections, state)
    {references, state} = build_references(footnote_defs, state)

    if state.node_count > @max_nodes do
      {:error, [err("node_limit_exceeded", "Markdown exceeds maximum node count of #{@max_nodes}", "/")]}
    else
      doc_id = make_doc_id(slug || title)

      ast = %{
        "version" => "1.0",
        "id" => doc_id,
        "lang" => lang,
        "title" => title,
        "subtitle" => subtitle,
        "summary" => summary,
        "meta" => %{
          "authors" => authors,
          "tags" => tags,
          "status" => status,
          "created" => fm["created"],
          "updated" => fm["updated"]
        },
        "sections" => sections,
        "references" => references
      }

      sha = :crypto.hash(:sha256, markdown) |> Base.encode16(case: :lower)

      {:ok,
       %{
         ast: ast,
         node_count: state.node_count,
         content_sha256: sha,
         summary_text: summary_text,
         slug: slug,
         frontmatter: fm
       }}
    end
  end

  defp consume_leading_h1([%MDEx.Heading{level: 1, nodes: children} | rest], fm_title) do
    heading_text = children |> inlines_from_mdex() |> inline_to_plain_text()

    cond do
      is_nil(fm_title) and heading_text != "" ->
        {heading_text, rest}

      is_binary(fm_title) and String.downcase(heading_text) == String.downcase(fm_title) ->
        {nil, rest}

      true ->
        {nil, [%MDEx.Heading{level: 1, nodes: children} | rest]}
    end
  end

  defp consume_leading_h1(nodes, _fm_title), do: {nil, nodes}

  # ---------------------------------------------------------------------------
  # Section tree builder (headings H1-H6 -> nested AST sections)
  # ---------------------------------------------------------------------------

  defp build_sections(nodes, state) do
    # Stack holds open sections ordered deepest-first: [{level, section_map}]
    {stack, top_sections, state} =
      Enum.reduce(nodes, {[], [], state}, fn node, {stack, top, st} ->
        case node do
          %MDEx.Heading{level: level, nodes: children} ->
            heading_text = children |> inlines_from_mdex() |> inline_to_plain_text()
            heading_text = if heading_text == "", do: "Section", else: heading_text
            {sec_id, st} = unique_heading_id(heading_text, st)
            st = inc_node(st)

            # Pop open sections at same or deeper level
            {stack, top} = pop_until_parent(stack, top, level)

            # Enforce max AST section nesting depth (16)
            eff_level =
              if length(stack) >= @max_section_depth - 1 do
                case stack do
                  [{parent_lvl, _} | _] -> parent_lvl
                  [] -> level
                end
              else
                level
              end

            {stack, top} =
              if eff_level == level do
                {stack, top}
              else
                pop_until_parent(stack, top, eff_level)
              end

            new_sec = %{
              "type" => "section",
              "id" => sec_id,
              "heading" => heading_text,
              "children" => []
            }

            {[{eff_level, new_sec} | stack], top, st}

          other ->
            {blocks, st} = convert_block(other, st)

            if blocks == [] do
              {stack, top, st}
            else
              case stack do
                [] ->
                  # Content before the first heading -> wrap in an Overview section
                  {sec_id, st} = unique_heading_id("Overview", st)
                  st = inc_node(st)

                  overview = %{
                    "type" => "section",
                    "id" => sec_id,
                    "heading" => "Overview",
                    "children" => blocks
                  }

                  {[{2, overview}], top, st}

                [{lvl, cur} | rest] ->
                  updated = Map.update!(cur, "children", &(&1 ++ blocks))
                  {[{lvl, updated} | rest], top, st}
              end
            end
        end
      end)

    {_empty, final_top} = pop_until_parent(stack, top_sections, 0)
    {final_top, state}
  end

  defp pop_until_parent([], top, _target_level), do: {[], top}

  defp pop_until_parent([{lvl, sec} | rest], top, target_level) when lvl >= target_level do
    case rest do
      [] ->
        pop_until_parent([], top ++ [sec], target_level)

      [{parent_lvl, parent} | tail] ->
        updated_parent = Map.update!(parent, "children", &(&1 ++ [sec]))
        pop_until_parent([{parent_lvl, updated_parent} | tail], top, target_level)
    end
  end

  defp pop_until_parent(stack, top, _target_level), do: {stack, top}

  defp ensure_non_empty_sections([], state) do
    {sec_id, state} = unique_heading_id("Overview", state)
    state = inc_node(state)

    section = %{
      "type" => "section",
      "id" => sec_id,
      "heading" => "Overview",
      "children" => []
    }

    {[section], state}
  end

  defp ensure_non_empty_sections(sections, state), do: {sections, state}

  # ---------------------------------------------------------------------------
  # Block converters
  # ---------------------------------------------------------------------------

  defp convert_block(%MDEx.Paragraph{nodes: children}, state) do
    convert_paragraph_segments(children, state)
  end

  defp convert_block(%MDEx.CodeBlock{info: info, literal: literal}, state) do
    {language, filename} = parse_code_info(info)
    content = String.replace_suffix(literal || "", "\n", "")

    if is_binary(language) and String.downcase(language) == "mermaid" do
      {id, state} = next_id("fig", state)
      state = inc_node(state)

      fig = %{
        "type" => "figure",
        "id" => id,
        "src" => nil,
        "alt" => filename || "Mermaid diagram",
        "caption" => if(filename, do: [%{"type" => "text", "text" => filename}], else: nil),
        "diagram" => %{
          "format" => "mermaid",
          "content" => String.trim(content)
        }
      }

      {[fig], state}
    else
      {id, state} = next_id("code", state)
      state = inc_node(state)

      block = %{
        "type" => "code",
        "id" => id,
        "language" => language,
        "filename" => filename,
        "caption" => nil,
        "content" => content
      }

      {[block], state}
    end
  end

  defp convert_block(%MDEx.List{list_type: list_type, nodes: items}, state) do
    {ast_items, state} = collect_list_items(items, [], 0, state)

    if ast_items == [] do
      {[], state}
    else
      {id, state} = next_id("list", state)
      state = inc_node(state)

      block = %{
        "type" => "list",
        "id" => id,
        "ordered" => list_type == :ordered,
        "items" => ast_items
      }

      {[block], state}
    end
  end

  defp convert_block(%MDEx.Table{alignments: aligns, nodes: rows}, state) do
    {header_rows, body_rows} = Enum.split_with(rows, &match?(%MDEx.TableRow{header: true}, &1))

    columns =
      case header_rows do
        [%MDEx.TableRow{nodes: cells} | _] ->
          cells
          |> Enum.with_index()
          |> Enum.map(fn {%MDEx.TableCell{nodes: cell_nodes}, idx} ->
            label = cell_nodes |> inlines_from_mdex() |> inline_to_plain_text()
            align = align_to_string(Enum.at(aligns || [], idx, :left))
            %{"label" => label, "align" => align}
          end)

        [] ->
          []
      end

    ast_rows =
      Enum.map(body_rows, fn %MDEx.TableRow{nodes: cells} ->
        Enum.map(cells, fn %MDEx.TableCell{nodes: cell_nodes} ->
          normalize_inlines(inlines_from_mdex(cell_nodes))
        end)
      end)

    if columns == [] and ast_rows == [] do
      {[], state}
    else
      {id, state} = next_id("tbl", state)
      state = inc_node(state)

      table = %{
        "type" => "table",
        "id" => id,
        "caption" => nil,
        "columns" => columns,
        "rows" => ast_rows
      }

      {[table], state}
    end
  end

  defp convert_block(%MDEx.Alert{alert_type: alert_type, title: title, nodes: children}, state) do
    kind = Map.get(@alert_kinds, alert_type, "note")
    paragraphs = extract_paragraphs(children)

    if paragraphs == [] and is_nil(blank_to_nil(title)) do
      {[], state}
    else
      {id, state} = next_id("callout", state)
      state = inc_node(state)

      callout = %{
        "type" => "callout",
        "id" => id,
        "kind" => kind,
        "title" => blank_to_nil(title),
        "paragraphs" => if(paragraphs == [], do: [[]], else: paragraphs)
      }

      {[callout], state}
    end
  end

  defp convert_block(%MDEx.BlockQuote{nodes: children}, state) do
    paragraphs = extract_paragraphs(children)

    if paragraphs == [] do
      {[], state}
    else
      {id, state} = next_id("q", state)
      state = inc_node(state)

      quote_block = %{
        "type" => "quote",
        "id" => id,
        "paragraphs" => paragraphs,
        "attribution" => nil
      }

      {[quote_block], state}
    end
  end

  # Raw HTML blocks are strictly dropped (never rendered as raw HTML / zero author JS).
  defp convert_block(%MDEx.HtmlBlock{}, state), do: {[], state}
  defp convert_block(%MDEx.ThematicBreak{}, state), do: {[], state}
  defp convert_block(%MDEx.FrontMatter{}, state), do: {[], state}
  defp convert_block(%MDEx.FootnoteDefinition{}, state), do: {[], state}
  defp convert_block(_, state), do: {[], state}

  # ---------------------------------------------------------------------------
  # Paragraph + Image splitting (standalone & mixed images -> figure blocks)
  # ---------------------------------------------------------------------------

  defp convert_paragraph_segments(children, state) do
    {segments, current} =
      Enum.reduce(children, {[], []}, fn
        %MDEx.Image{} = img, {segs, cur} ->
          segs = if cur != [], do: [{:inlines, Enum.reverse(cur)} | segs], else: segs
          {[{:image, img} | segs], []}

        node, {segs, cur} ->
          {segs, [node | cur]}
      end)

    segments =
      if current != [], do: [{:inlines, Enum.reverse(current)} | segments], else: segments

    segments
    |> Enum.reverse()
    |> Enum.reduce({[], state}, fn
      {:inlines, nodes}, {acc, st} ->
        inlines = normalize_inlines(inlines_from_mdex(nodes))

        if inlines == [] do
          {acc, st}
        else
          {id, st} = next_id("p", st)
          st = inc_node(st)
          {acc ++ [%{"type" => "paragraph", "id" => id, "children" => inlines}], st}
        end

      {:image, %MDEx.Image{url: url, title: title, nodes: alt_nodes}}, {acc, st} ->
        alt = alt_nodes |> inlines_from_mdex() |> inline_to_plain_text()
        title_clean = blank_to_nil(title)
        url_clean = blank_to_nil(url)
        {id, st} = next_id("fig", st)
        st = inc_node(st)

        fig = build_figure(id, url_clean, alt, title_clean)
        {acc ++ [fig], st}
    end)
  end

  defp build_figure(id, url, alt, title) do
    cond do
      is_binary(url) and Validator.safe_asset_path?(url) ->
        caption_text = title || blank_to_nil(alt)

        %{
          "type" => "figure",
          "id" => id,
          "src" => url,
          "alt" => alt,
          "caption" => if(caption_text, do: [%{"type" => "text", "text" => caption_text}], else: nil),
          "diagram" => nil
        }

      is_binary(url) and safe_href?(url) ->
        # Renderer/CSP only inline local uploaded assets; keep safe external image URLs as caption links
        label = title || blank_to_nil(alt) || url

        %{
          "type" => "figure",
          "id" => id,
          "src" => nil,
          "alt" => alt,
          "caption" => [%{"type" => "link", "href" => url, "title" => title, "text" => label}],
          "diagram" => nil
        }

      true ->
        caption_text = title || blank_to_nil(alt)

        %{
          "type" => "figure",
          "id" => id,
          "src" => nil,
          "alt" => alt,
          "caption" => if(caption_text, do: [%{"type" => "text", "text" => caption_text}], else: nil),
          "diagram" => nil
        }
    end
  end

  # ---------------------------------------------------------------------------
  # List item flattening (supports GFM task lists & nested lists cleanly)
  # ---------------------------------------------------------------------------

  defp collect_list_items([], acc, _depth, state), do: {Enum.reverse(acc), state}

  defp collect_list_items([item | rest], acc, depth, state) do
    {prefix, children} =
      case item do
        %MDEx.TaskItem{checked: true, nodes: ch} -> {"☑ ", ch}
        %MDEx.TaskItem{checked: false, nodes: ch} -> {"☐ ", ch}
        %MDEx.ListItem{nodes: ch} -> {"", ch}
        _ -> {"", []}
      end

    indent = String.duplicate("  ", depth)
    {nested_lists, inline_blocks} = Enum.split_with(children, &match?(%MDEx.List{}, &1))

    inlines =
      inline_blocks
      |> Enum.flat_map(fn
        %MDEx.Paragraph{nodes: n} -> inlines_from_mdex(n)
        %MDEx.CodeBlock{literal: lit} -> [%{"type" => "code", "text" => String.trim_trailing(lit || "", "\n")}]
        %MDEx.BlockQuote{nodes: n} -> n |> extract_paragraphs() |> Enum.intersperse([%{"type" => "text", "text" => " "}]) |> List.flatten()
        _ -> []
      end)
      |> then(fn list ->
        lead = indent <> prefix
        if lead != "", do: [%{"type" => "text", "text" => lead} | list], else: list
      end)
      |> normalize_inlines()

    acc = if inlines != [], do: [inlines | acc], else: acc

    {acc, state} =
      Enum.reduce(nested_lists, {acc, state}, fn %MDEx.List{nodes: sub_items}, {a, st} ->
        {flattened_sub, st} = collect_list_items(sub_items, [], depth + 1, st)
        {Enum.reverse(flattened_sub) ++ a, st}
      end)

    collect_list_items(rest, acc, depth, state)
  end

  defp extract_paragraphs(nodes) do
    nodes
    |> Enum.flat_map(fn
      %MDEx.Paragraph{nodes: ch} ->
        inlines = normalize_inlines(inlines_from_mdex(ch))
        if inlines == [], do: [], else: [inlines]

      %MDEx.CodeBlock{literal: lit} ->
        code = String.replace_suffix(lit || "", "\n", "")
        if code == "", do: [], else: [[%{"type" => "code", "text" => code}]]

      %MDEx.BlockQuote{nodes: nested} ->
        extract_paragraphs(nested)

      %MDEx.Alert{nodes: nested} ->
        extract_paragraphs(nested)

      %MDEx.List{nodes: items} ->
        {list_items, _} = collect_list_items(items, [], 0, %{used_ids: MapSet.new(), counters: %{}, node_count: 0})
        list_items

      _ ->
        []
    end)
  end

  # ---------------------------------------------------------------------------
  # Footnote definitions -> AST references bibliography
  # ---------------------------------------------------------------------------

  defp build_references(defs, state) do
    Enum.map_reduce(defs, state, fn %MDEx.FootnoteDefinition{name: name, nodes: children}, st ->
      ref_id = footnote_ref_id(name)
      paragraphs = extract_paragraphs(children)
      flat_inlines = List.flatten(paragraphs)
      note_text = inline_to_plain_text(flat_inlines)

      url =
        Enum.find_value(flat_inlines, fn
          %{"type" => "link", "href" => href} -> if safe_href?(href), do: href, else: nil
          _ -> nil
        end)

      ref = %{
        "id" => ref_id,
        "title" => "Footnote #{name}",
        "authors" => nil,
        "url" => url,
        "year" => nil,
        "note" => blank_to_nil(note_text)
      }

      {ref, inc_node(st)}
    end)
  end

  defp footnote_ref_id(name) do
    slug =
      name
      |> to_string()
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9_-]+/, "-")
      |> String.trim("-")

    if slug == "", do: "fn", else: "fn-#{slug}"
  end

  # ---------------------------------------------------------------------------
  # Inline conversion (CommonMark + GFM + strict URL allowlist)
  # ---------------------------------------------------------------------------

  defp inlines_from_mdex(nodes) when is_list(nodes) do
    Enum.flat_map(nodes, &inline_from_mdex/1)
  end

  defp inline_from_mdex(%MDEx.Text{literal: text}) when is_binary(text) do
    [%{"type" => "text", "text" => text}]
  end

  defp inline_from_mdex(%MDEx.SoftBreak{}), do: [%{"type" => "text", "text" => " "}]
  defp inline_from_mdex(%MDEx.LineBreak{}), do: [%{"type" => "text", "text" => " "}]

  defp inline_from_mdex(%MDEx.Code{literal: text}) when is_binary(text) do
    [%{"type" => "code", "text" => text}]
  end

  defp inline_from_mdex(%MDEx.Strong{nodes: children}) do
    case normalize_inlines(inlines_from_mdex(children)) do
      [] -> []
      inlines -> [%{"type" => "strong", "children" => inlines}]
    end
  end

  defp inline_from_mdex(%MDEx.Emph{nodes: children}) do
    case normalize_inlines(inlines_from_mdex(children)) do
      [] -> []
      inlines -> [%{"type" => "em", "children" => inlines}]
    end
  end

  defp inline_from_mdex(%MDEx.Strikethrough{nodes: children}) do
    case normalize_inlines(inlines_from_mdex(children)) do
      [] -> []
      inlines -> [%{"type" => "strike", "children" => inlines}]
    end
  end

  defp inline_from_mdex(%MDEx.Link{url: url, title: title, nodes: children}) do
    label = children |> inlines_from_mdex() |> inline_to_plain_text()
    url_clean = blank_to_nil(url)
    display = if label == "", do: url_clean || "", else: label

    if is_binary(url_clean) and safe_href?(url_clean) do
      [
        %{
          "type" => "link",
          "href" => url_clean,
          "title" => blank_to_nil(title),
          "text" => display
        }
      ]
    else
      if display == "", do: [], else: [%{"type" => "text", "text" => display}]
    end
  end

  defp inline_from_mdex(%MDEx.FootnoteReference{name: name, ref_num: num}) do
    ref_id = footnote_ref_id(name)
    label = "[#{num || name}]"
    [%{"type" => "cite", "ref" => ref_id, "text" => label}]
  end

  defp inline_from_mdex(%MDEx.Image{nodes: alt_nodes}) do
    alt = alt_nodes |> inlines_from_mdex() |> inline_to_plain_text()
    if alt == "", do: [], else: [%{"type" => "text", "text" => alt}]
  end

  # Raw inline HTML is strictly stripped (zero author-supplied HTML/JS).
  defp inline_from_mdex(%MDEx.HtmlInline{}), do: []
  defp inline_from_mdex(_), do: []

  defp normalize_inlines(nodes) do
    nodes
    |> merge_text_nodes()
    |> Enum.reject(fn
      %{"type" => "text", "text" => ""} -> true
      _ -> false
    end)
  end

  defp merge_text_nodes(nodes) do
    nodes
    |> Enum.reduce([], fn
      %{"type" => "text", "text" => t}, [%{"type" => "text", "text" => prev} | rest] ->
        [%{"type" => "text", "text" => prev <> t} | rest]

      node, acc ->
        [node | acc]
    end)
    |> Enum.reverse()
  end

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
    |> String.replace(~r/\s+/u, " ")
    |> String.trim()
  end

  # ---------------------------------------------------------------------------
  # Helpers (URL safety, IDs, code fence info parsing)
  # ---------------------------------------------------------------------------

  defp safe_href?(url) when is_binary(url) do
    trimmed = String.trim(url)

    cond do
      trimmed == "" -> false
      String.match?(trimmed, ~r/[\x00-\x1f\x7f]/) -> false
      String.contains?(trimmed, "\\") -> false
      String.starts_with?(trimmed, "//") -> false
      String.starts_with?(trimmed, "#") -> not String.match?(trimmed, ~r/\s/)
      String.match?(trimmed, ~r/^https?:\/\/[^\s]+$/i) -> true
      String.match?(trimmed, ~r/^mailto:[^\s]+$/i) -> true
      true -> false
    end
  end

  defp safe_href?(_), do: false

  defp parse_code_info(nil), do: {nil, nil}
  defp parse_code_info(""), do: {nil, nil}

  defp parse_code_info(info) when is_binary(info) do
    parts = String.split(String.trim(info), ~r/\s+/, trim: true)

    case parts do
      [] ->
        {nil, nil}

      [lang | rest] ->
        filename =
          Enum.find_value(rest, fn token ->
            case Regex.run(~r/^(?:filename|title)=["']?([^"']+)["']?$/i, token) do
              [_, name] -> blank_to_nil(name)
              _ -> nil
            end
          end)

        {blank_to_nil(lang), filename}
    end
  end

  defp align_to_string(:center), do: "center"
  defp align_to_string(:right), do: "right"
  defp align_to_string(_), do: "left"

  defp unique_heading_id(heading, state) do
    base =
      heading
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")
      |> String.slice(0, 60)
      |> String.trim("-")

    base = if base == "", do: "sec", else: base

    if MapSet.member?(state.used_ids, base) do
      next_suffixed_id(base, 2, state)
    else
      {base, %{state | used_ids: MapSet.put(state.used_ids, base)}}
    end
  end

  defp next_suffixed_id(base, n, state) do
    candidate = "#{base}-#{n}"

    if MapSet.member?(state.used_ids, candidate) do
      next_suffixed_id(base, n + 1, state)
    else
      {candidate, %{state | used_ids: MapSet.put(state.used_ids, candidate)}}
    end
  end

  defp next_id(prefix, %{used_ids: used, counters: counters} = state) do
    n = Map.get(counters, prefix, 0) + 1
    candidate = "#{prefix}-#{n}"
    counters = Map.put(counters, prefix, n)

    if MapSet.member?(used, candidate) do
      next_id(prefix, %{state | counters: counters})
    else
      {candidate, %{state | used_ids: MapSet.put(used, candidate), counters: counters}}
    end
  end

  defp inc_node(%{node_count: c} = state), do: %{state | node_count: c + 1}

  defp make_doc_id(title) do
    slug =
      title
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/u, "-")
      |> String.trim("-")
      |> String.slice(0, 40)

    if slug == "", do: "doc-untitled", else: "doc-#{slug}"
  end

  defp to_opts_map(opts) when is_map(opts) do
    Map.new(opts, fn {k, v} -> {to_string(k), v} end)
  end

  defp to_opts_map(opts) when is_list(opts) do
    Map.new(opts, fn {k, v} -> {to_string(k), v} end)
  end

  defp to_opts_map(_), do: %{}

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(str) when is_binary(str) do
    case String.trim(str) do
      "" -> nil
      trimmed -> trimmed
    end
  end

  defp err(code, message, path, line \\ nil) do
    %{code: code, message: message, path: path, line: line}
  end
end
