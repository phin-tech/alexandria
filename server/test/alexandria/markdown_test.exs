defmodule Alexandria.MarkdownTest do
  use ExUnit.Case, async: true

  alias Alexandria.Markdown

  test "parses CommonMark + GFM document with frontmatter into AST v1.0" do
    md = """
    ---
    title: Service Mesh Notes
    subtitle: Migration Checklist
    summary: Key steps for moving to ambient mode.
    authors:
      - Sam
      - Alex
    tags: [istio, kubernetes]
    status: review
    lang: en
    slug: service-mesh-notes
    created: 2026-12-20
    ---

    # Service Mesh Notes

    Intro paragraph with **bold**, *italic*, ~~deprecated~~, `code`, [docs](https://example.com/docs "Docs"), https://auto.example.com, and a footnote[^1].

    - Regular bullet
    - [x] Verify ztunnel
    - [ ] Roll out waypoints
      - Nested detail

    1. First step
    2. Second step

    ## Architecture

    | Component | Mode | Latency |
    |:---|:---:|---:|
    | ztunnel | Node | 0.4ms |
    | waypoint | **L7** | 1.2ms |

    > A plain blockquote.

    > [!WARNING]
    > Check mTLS strict mode before cutting over.

    ```yaml filename=mesh.yaml
    apiVersion: install.istio.io/v1alpha1
    ```

    ```mermaid
    graph LR
      A --> B
    ```

    ![Architecture diagram](arch.png "Ambient Topology")

    ![External diagram](https://cdn.example.com/diag.png "Remote")

    ### Nested Subheading

    More narrative.

    ---

    [^1]: See the Istio docs at https://istio.io/latest/docs/
    """

    assert {:ok, result} = Markdown.validate(md)
    ast = result.ast

    assert ast["version"] == "1.0"
    assert ast["id"] == "doc-service-mesh-notes"
    assert ast["title"] == "Service Mesh Notes"
    assert ast["subtitle"] == "Migration Checklist"
    assert result.summary_text == "Key steps for moving to ambient mode."
    assert result.slug == "service-mesh-notes"
    assert ast["meta"]["authors"] == ["Sam", "Alex"]
    assert ast["meta"]["tags"] == ["istio", "kubernetes"]
    assert ast["meta"]["status"] == "review"
    assert ast["meta"]["created"] == "2026-12-20"
    assert String.length(result.content_sha256) == 64

    # Leading H1 matching frontmatter title was consumed cleanly (not duplicated)
    assert [overview, arch] = ast["sections"]
    assert overview["heading"] == "Overview"
    assert arch["heading"] == "Architecture"

    # Inline formatting including GFM strike, autolink, and footnote cite
    [intro_p, ul, ol] = overview["children"]
    assert intro_p["type"] == "paragraph"
    assert Enum.any?(intro_p["children"], &(&1["type"] == "strong"))
    assert Enum.any?(intro_p["children"], &(&1["type"] == "em"))
    assert Enum.any?(intro_p["children"], &(&1["type"] == "strike"))
    assert Enum.any?(intro_p["children"], &(&1["type"] == "code"))
    assert Enum.any?(intro_p["children"], &(&1["type"] == "link" and &1["href"] == "https://example.com/docs" and &1["title"] == "Docs"))
    assert Enum.any?(intro_p["children"], &(&1["type"] == "link" and &1["href"] == "https://auto.example.com"))
    assert Enum.any?(intro_p["children"], &(&1["type"] == "cite" and &1["ref"] == "fn-1"))

    # Task list & nested item preserved
    assert ul["type"] == "list"
    refute ul["ordered"]
    ul_texts = Enum.map(ul["items"], fn inlines -> Enum.map_join(inlines, "", &(&1["text"] || "")) end)
    assert Enum.any?(ul_texts, &String.starts_with?(&1, "☑ "))
    assert Enum.any?(ul_texts, &String.starts_with?(&1, "☐ "))
    assert Enum.any?(ul_texts, &String.contains?(&1, "Nested detail"))

    assert ol["type"] == "list"
    assert ol["ordered"]

    # Architecture section: table, quote, alert callout, code, mermaid figure, local & external figures, nested H3
    assert [table, quote_blk, callout, code_blk, mermaid_fig, local_fig, ext_fig, nested_sec] = arch["children"]

    assert table["type"] == "table"
    assert table["columns"] == [
             %{"label" => "Component", "align" => "left"},
             %{"label" => "Mode", "align" => "center"},
             %{"label" => "Latency", "align" => "right"}
           ]
    assert length(table["rows"]) == 2

    assert quote_blk["type"] == "quote"
    assert callout["type"] == "callout"
    assert callout["kind"] == "warning"

    assert code_blk["type"] == "code"
    assert code_blk["language"] == "yaml"
    assert code_blk["filename"] == "mesh.yaml"

    assert mermaid_fig["type"] == "figure"
    assert mermaid_fig["diagram"] == %{"format" => "mermaid", "content" => "graph LR\n  A --> B"}

    assert local_fig["type"] == "figure"
    assert local_fig["src"] == "arch.png"
    assert local_fig["alt"] == "Architecture diagram"

    assert ext_fig["type"] == "figure"
    assert is_nil(ext_fig["src"])
    assert [%{"type" => "link", "href" => "https://cdn.example.com/diag.png"}] = ext_fig["caption"]

    assert nested_sec["type"] == "section"
    assert nested_sec["heading"] == "Nested Subheading"

    # Footnotes -> references bibliography
    assert [ref] = ast["references"]
    assert ref["id"] == "fn-1"
    assert ref["url"] == "https://istio.io/latest/docs/"
    assert ref["note"] =~ "Istio docs"
  end

  test "strips raw HTML blocks/inlines and unsafe URLs" do
    md = """
    # Security Test

    <script>alert('xss')</script>

    Hello <img src=x onerror=alert(1)> [click](javascript:alert(1)) and [data](data:text/html,boom).

    <div onclick="evil()">bad block</div>
    """

    assert {:ok, %{ast: ast}} = Markdown.validate(md)
    json = Jason.encode!(ast)

    refute json =~ "<script"
    refute json =~ "onerror"
    refute json =~ "onclick"
    refute json =~ "javascript:"
    refute json =~ "data:text/html"
    assert json =~ "click"
    assert json =~ "data"
  end

  test "derives title from leading H1 when no frontmatter is present and produces deterministic IDs" do
    md = "# My Report\n\nFirst paragraph.\n\n## Details\n\nSecond paragraph.\n"

    assert {:ok, r1} = Markdown.validate(md)
    assert {:ok, r2} = Markdown.validate(md)
    assert r1.ast == r2.ast
    assert r1.content_sha256 == r2.content_sha256
    assert r1.ast["title"] == "My Report"
    assert [overview, details] = r1.ast["sections"]
    assert overview["heading"] == "Overview"
    assert details["heading"] == "Details"
  end

  test "enforces size, encoding, null byte, empty, and frontmatter validation errors" do
    assert {:error, [%{code: "invalid_input"}]} = Markdown.validate(123)
    assert {:error, [%{code: "empty_document"}]} = Markdown.validate("   \n  ")
    assert {:error, [%{code: "null_byte"}]} = Markdown.validate("hi\0bye")
    assert {:error, [%{code: "invalid_encoding"}]} = Markdown.validate(<<0xFF, 0xFE>>)
    assert {:error, [%{code: "size_limit_exceeded"}]} = Markdown.validate(String.duplicate("a", 5 * 1024 * 1024 + 1))
    assert {:error, [%{code: "invalid_frontmatter"}]} = Markdown.validate("---\ntitle: [unclosed\n---\n\n# Body\n")
  end

  test "validates what-is-alexandria.xml and exports AST v1.0 cleanly to GFM Markdown" do
    xml = File.read!(Path.expand("../../../spec/examples/what-is-alexandria.xml", __DIR__))
    assert {:ok, %{ast: ast}} = Alexandria.XML.Validator.validate(xml)

    md = Markdown.from_ast(ast)
    assert md =~ "# What is Alexandria?"
    assert md =~ "```mermaid"
    assert md =~ "> [!TIP]"
    assert md =~ "> [!WARNING]"
    assert md =~ "| Format | Best For |"
    assert md =~ "| Platform Capability Surface |" == false
    assert md =~ "**Platform Capability Surface**"
    assert md =~ "[^ref-mcp]:"

    # Exported Markdown re-parses cleanly back into AST v1.0
    assert {:ok, %{ast: reparsed}} = Markdown.validate(md)
    assert reparsed["title"] == "What is Alexandria?"
    assert length(reparsed["sections"]) >= 5
  end
end
