defmodule Alexandria.Export.Docx do
  @moduledoc """
  Generates a clean, valid Office Open XML (`.docx`) binary directly from
  Alexandria's normalized AST v1.0 using Erlang/OTP's built-in `:zip` module.
  Zero external dependencies or binaries required.
  """

  @spec from_ast(map()) :: {:ok, binary()} | {:error, term()}
  def from_ast(ast) when is_map(ast) do
    document_xml = build_document_xml(ast)

    files = [
      {~c"[Content_Types].xml", content_types_xml()},
      {~c"_rels/.rels", root_rels_xml()},
      {~c"word/_rels/document.xml.rels", document_rels_xml()},
      {~c"word/styles.xml", styles_xml()},
      {~c"word/document.xml", document_xml}
    ]

    case :zip.create(~c"document.docx", files, [:memory]) do
      {:ok, {_name, bytes}} -> {:ok, bytes}
      {:error, reason} -> {:error, reason}
    end
  end

  defp build_document_xml(ast) do
    title_p = paragraph_xml(Map.get(ast, "title") || "Untitled", "Title")

    subtitle_p =
      case Map.get(ast, "subtitle") do
        s when is_binary(s) and s != "" -> [paragraph_xml(s, "Subtitle")]
        _ -> []
      end

    summary_p =
      case Map.get(ast, "summary") do
        inlines when is_list(inlines) and inlines != [] ->
          [inline_paragraph_xml(inlines, "Normal")]

        _ ->
          []
      end

    sections_xml =
      (Map.get(ast, "sections") || [])
      |> Enum.flat_map(&section_xml(&1, 1))

    refs_xml =
      case Map.get(ast, "references") || [] do
        [] ->
          []

        refs ->
          ref_ps =
            refs
            |> Enum.with_index(1)
            |> Enum.map(fn {r, idx} ->
              parts =
                [
                  "[#{idx}] #{r["title"] || ""}",
                  r["authors"],
                  r["year"],
                  r["url"]
                ]
                |> Enum.filter(&(is_binary(&1) and &1 != ""))
                |> Enum.join(" · ")

              paragraph_xml(parts, "Normal")
            end)

          [paragraph_xml("References", "Heading1") | ref_ps]
      end

    body = Enum.join([title_p] ++ subtitle_p ++ summary_p ++ sections_xml ++ refs_xml, "\n")

    """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
      <w:body>
    #{body}
        <w:sectPr>
          <w:pgSz w:w="12240" w:h="15840"/>
          <w:pgMar w:top="1440" w:right="1440" w:bottom="1440" w:left="1440"/>
        </w:sectPr>
      </w:body>
    </w:document>
    """
  end

  defp section_xml(%{"type" => "section"} = sec, depth) do
    heading_style = if depth <= 1, do: "Heading1", else: "Heading2"
    heading = paragraph_xml(sec["heading"] || "", heading_style)
    children = Enum.flat_map(sec["children"] || [], &block_xml(&1, depth + 1))
    [heading | children]
  end

  defp block_xml(%{"type" => "section"} = sec, depth), do: section_xml(sec, depth)

  defp block_xml(%{"type" => "paragraph", "children" => inlines}, _depth) do
    [inline_paragraph_xml(inlines, "Normal")]
  end

  defp block_xml(%{"type" => "list", "items" => items, "ordered" => ordered}, _depth) do
    items
    |> Enum.with_index(1)
    |> Enum.map(fn {inlines, idx} ->
      prefix = if ordered, do: "#{idx}. ", else: "• "
      inline_paragraph_xml([%{"type" => "text", "text" => prefix} | inlines], "Normal")
    end)
  end

  defp block_xml(%{"type" => "code"} = code, _depth) do
    label = code["filename"] || code["language"]
    hdr = if is_binary(label) and label != "", do: [paragraph_xml("[Code: #{label}]", "Subtitle")], else: []
    hdr ++ [paragraph_xml(code["content"] || "", "CodeBlock")]
  end

  defp block_xml(%{"type" => "callout"} = co, _depth) do
    title = co["title"] || String.capitalize(co["kind"] || "note")
    hdr = [paragraph_xml("#{String.upcase(co["kind"] || "note")}: #{title}", "Heading2")]
    ps = Enum.map(co["paragraphs"] || [], &inline_paragraph_xml(&1, "Quote"))
    hdr ++ ps
  end

  defp block_xml(%{"type" => "comparison"} = cmp, _depth) do
    label = cmp["label"] || "Comparison"

    [
      paragraph_xml(label, "Heading2"),
      inline_paragraph_xml([%{"type" => "strong", "children" => [%{"type" => "text", "text" => "Plain: "}]} | cmp["plain"] || []], "Normal"),
      inline_paragraph_xml([%{"type" => "strong", "children" => [%{"type" => "text", "text" => "Technical: "}]} | cmp["technical"] || []], "Normal")
    ]
  end

  defp block_xml(%{"type" => "definition"} = d, _depth) do
    [
      inline_paragraph_xml(
        [%{"type" => "strong", "children" => [%{"type" => "text", "text" => "#{d["term"]}: "}]} | d["meaning"] || []],
        "Normal"
      )
    ]
  end

  defp block_xml(%{"type" => "quote"} = q, _depth) do
    ps = Enum.map(q["paragraphs"] || [], &inline_paragraph_xml(&1, "Quote"))
    attr = if is_binary(q["attribution"]) and q["attribution"] != "", do: [paragraph_xml("— #{q["attribution"]}", "Subtitle")], else: []
    ps ++ attr
  end

  defp block_xml(%{"type" => "math"} = m, _depth) do
    [paragraph_xml(m["content"] || "", "CodeBlock")] ++
      if is_binary(m["caption"]) and m["caption"] != "", do: [paragraph_xml(m["caption"], "Subtitle")], else: []
  end

  defp block_xml(%{"type" => "table"} = tbl, _depth) do
    cols = tbl["columns"] || []
    rows = tbl["rows"] || []

    header_row =
      if cols != [] do
        cells =
          Enum.map(cols, fn c ->
            "<w:tc><w:p><w:r><w:rPr><w:b/></w:rPr><w:t xml:space=\"preserve\">#{esc(c["label"] || "")}</w:t></w:r></w:p></w:tc>"
          end)

        "<w:tr>#{Enum.join(cells)}</w:tr>"
      else
        ""
      end

    body_rows =
      Enum.map(rows, fn row ->
        cells =
          Enum.map(row, fn cell_inlines ->
            "<w:tc>#{inline_paragraph_xml(cell_inlines, "Normal")}</w:tc>"
          end)

        "<w:tr>#{Enum.join(cells)}</w:tr>"
      end)

    cap = if is_binary(tbl["caption"]) and tbl["caption"] != "", do: [paragraph_xml(tbl["caption"], "Subtitle")], else: []

    cap ++
      [
        """
        <w:tbl>
          <w:tblPr>
            <w:tblBorders>
              <w:top w:val="single" w:sz="4" w:color="CBD5E1"/>
              <w:left w:val="single" w:sz="4" w:color="CBD5E1"/>
              <w:bottom w:val="single" w:sz="4" w:color="CBD5E1"/>
              <w:right w:val="single" w:sz="4" w:color="CBD5E1"/>
              <w:insideH w:val="single" w:sz="4" w:color="E2E8F0"/>
              <w:insideV w:val="single" w:sz="4" w:color="E2E8F0"/>
            </w:tblBorders>
          </w:tblPr>
          #{header_row}
          #{Enum.join(body_rows, "\n")}
        </w:tbl>
        """
      ]
  end

  defp block_xml(%{"type" => "chart"} = ch, _depth) do
    title = ch["title"] || "Chart (#{ch["chart_type"]})"
    rows =
      Enum.flat_map(ch["series"] || [], fn s ->
        Enum.map(s["points"] || [], fn pt ->
          "#{s["name"]} — #{pt["label"]}: #{pt["value"]}#{if ch["unit"], do: " #{ch["unit"]}", else: ""}"
        end)
      end)

    [paragraph_xml("[#{title}]", "Heading2") | Enum.map(rows, &paragraph_xml(&1, "Normal"))]
  end

  defp block_xml(%{"type" => "figure"} = fig, _depth) do
    desc = fig["alt"] || "Figure"
    cap =
      case fig["caption"] do
        inlines when is_list(inlines) and inlines != [] -> [inline_paragraph_xml(inlines, "Subtitle")]
        _ -> []
      end

    diag =
      case fig["diagram"] do
        %{"format" => fmt, "content" => content} ->
          [paragraph_xml("[Diagram: #{fmt}]", "Subtitle"), paragraph_xml(content || "", "CodeBlock")]

        _ ->
          []
      end

    [paragraph_xml("[Figure: #{desc}]", "Subtitle")] ++ diag ++ cap
  end

  defp block_xml(_, _), do: []

  defp paragraph_xml(text, style) do
    "<w:p><w:pPr><w:pStyle w:val=\"#{style}\"/></w:pPr><w:r><w:t xml:space=\"preserve\">#{esc(text)}</w:t></w:r></w:p>"
  end

  defp inline_paragraph_xml(inlines, style) when is_list(inlines) do
    runs = inlines |> Enum.flat_map(&inline_runs(&1, %{})) |> Enum.join("")
    "<w:p><w:pPr><w:pStyle w:val=\"#{style}\"/></w:pPr>#{runs}</w:p>"
  end

  defp inline_runs(%{"type" => "text", "text" => text}, fmt) do
    [run_xml(text, fmt)]
  end

  defp inline_runs(%{"type" => "strong", "children" => children}, fmt) do
    Enum.flat_map(children, &inline_runs(&1, Map.put(fmt, :bold, true)))
  end

  defp inline_runs(%{"type" => "em", "children" => children}, fmt) do
    Enum.flat_map(children, &inline_runs(&1, Map.put(fmt, :italic, true)))
  end

  defp inline_runs(%{"type" => "strike", "children" => children}, fmt) do
    Enum.flat_map(children, &inline_runs(&1, Map.put(fmt, :strike, true)))
  end

  defp inline_runs(%{"type" => "code", "text" => text}, fmt) do
    [run_xml(text, Map.put(fmt, :mono, true))]
  end

  defp inline_runs(%{"type" => "math", "text" => text}, fmt) do
    [run_xml(text, Map.put(fmt, :italic, true))]
  end

  defp inline_runs(%{"type" => "link", "text" => text, "href" => href}, fmt) do
    label = if href && href != "", do: "#{text} (#{href})", else: text
    [run_xml(label, Map.put(fmt, :underline, true))]
  end

  defp inline_runs(%{"type" => "cite", "text" => text}, fmt) do
    [run_xml("[#{text}]", fmt)]
  end

  defp inline_runs(%{"type" => "term", "text" => text}, fmt) do
    [run_xml(text, Map.put(fmt, :italic, true))]
  end

  defp inline_runs(_, _), do: []

  defp run_xml(text, fmt) do
    rpr =
      [
        if(fmt[:bold], do: "<w:b/>"),
        if(fmt[:italic], do: "<w:i/>"),
        if(fmt[:strike], do: "<w:strike/>"),
        if(fmt[:underline], do: "<w:u w:val=\"single\"/>"),
        if(fmt[:mono], do: "<w:rFonts w:ascii=\"Consolas\" w:hAnsi=\"Consolas\"/>")
      ]
      |> Enum.reject(&is_nil/1)
      |> Enum.join("")

    pr = if rpr == "", do: "", else: "<w:rPr>#{rpr}</w:rPr>"
    "<w:r>#{pr}<w:t xml:space=\"preserve\">#{esc(text || "")}</w:t></w:r>"
  end

  defp esc(str) when is_binary(str) do
    str
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end

  defp esc(other), do: esc(to_string(other))

  defp content_types_xml do
    """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
      <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
      <Default Extension="xml" ContentType="application/xml"/>
      <Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>
      <Override PartName="/word/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.styles+xml"/>
    </Types>
    """
  end

  defp root_rels_xml do
    """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>
    </Relationships>
    """
  end

  defp document_rels_xml do
    """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
      <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
    </Relationships>
    """
  end

  defp styles_xml do
    """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <w:styles xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">
      <w:style w:type="paragraph" w:default="1" w:styleId="Normal">
        <w:name w:val="Normal"/>
        <w:rPr><w:rFonts w:ascii="Georgia" w:hAnsi="Georgia"/><w:sz w:val="22"/></w:rPr>
        <w:pPr><w:spacing w:after="140" w:line="280" w:lineRule="auto"/></w:pPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="Title">
        <w:name w:val="Title"/>
        <w:rPr><w:b/><w:sz w:val="44"/></w:rPr>
        <w:pPr><w:spacing w:after="120"/></w:pPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="Subtitle">
        <w:name w:val="Subtitle"/>
        <w:rPr><w:i/><w:color w:val="64748B"/><w:sz w:val="22"/></w:rPr>
        <w:pPr><w:spacing w:after="180"/></w:pPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="Heading1">
        <w:name w:val="Heading 1"/>
        <w:rPr><w:b/><w:sz w:val="32"/></w:rPr>
        <w:pPr><w:spacing w:before="280" w:after="120"/></w:pPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="Heading2">
        <w:name w:val="Heading 2"/>
        <w:rPr><w:b/><w:sz w:val="26"/></w:rPr>
        <w:pPr><w:spacing w:before="200" w:after="80"/></w:pPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="CodeBlock">
        <w:name w:val="Code Block"/>
        <w:rPr><w:rFonts w:ascii="Consolas" w:hAnsi="Consolas"/><w:sz w:val="18"/></w:rPr>
        <w:pPr><w:shd w:val="clear" w:color="auto" w:fill="F1F5F9"/><w:spacing w:after="120"/></w:pPr>
      </w:style>
      <w:style w:type="paragraph" w:styleId="Quote">
        <w:name w:val="Quote"/>
        <w:rPr><w:i/><w:color w:val="334155"/></w:rPr>
        <w:pPr><w:ind w:left="480"/><w:spacing w:after="120"/></w:pPr>
      </w:style>
    </w:styles>
    """
  end
end
