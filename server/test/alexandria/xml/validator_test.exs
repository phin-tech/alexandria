defmodule Alexandria.XML.ValidatorTest do
  use ExUnit.Case, async: true

  alias Alexandria.XML.Validator

  @example_path Path.expand("../../../../spec/examples/istio-migration.xml", __DIR__)

  describe "validating spec/examples/istio-migration.xml" do
    test "validates successfully and produces exact AST v1.0 shape" do
      xml = File.read!(@example_path)
      assert {:ok, result} = Validator.validate(xml)

      assert is_binary(result.content_sha256)
      assert String.length(result.content_sha256) == 64
      assert result.node_count > 10
      assert is_binary(result.summary_text)
      assert result.summary_text =~ "phased migration"

      ast = result.ast
      assert ast["version"] == "1.0"
      assert ast["id"] == "istio-migration-proposal"
      assert ast["lang"] == "en"
      assert ast["title"] == "Istio Migration Proposal"
      assert ast["subtitle"] == "Adopting Ambient Mode for cluster service-to-service communication"
      assert is_list(ast["summary"])

      assert ast["meta"] == %{
               "authors" => ["Platform Engineering"],
               "tags" => ["networking", "istio", "architecture"],
               "status" => "review",
               "created" => "2026-12-20T10:00:00Z",
               "updated" => nil
             }

      assert length(ast["sections"]) == 3
      [overview, eval, rollout] = ast["sections"]

      assert overview["type"] == "section"
      assert overview["id"] == "overview"
      assert overview["heading"] == "Architecture Overview"

      cmp = Enum.find(overview["children"], &(&1["type"] == "comparison"))
      assert cmp["id"] == "ambient-mode"
      assert cmp["label"] == "Dataplane architecture"
      assert is_list(cmp["plain"])
      assert is_list(cmp["technical"])

      def_node = Enum.find(overview["children"], &(&1["id"] == "def-ztunnel"))
      assert def_node["type"] == "definition"
      assert def_node["term"] == "ztunnel"
      assert is_list(def_node["meaning"])

      code_node = Enum.find(overview["children"], &(&1["type"] == "code"))
      assert code_node["id"] == "ns-label"
      assert code_node["language"] == "yaml"
      assert code_node["filename"] == "namespace.yaml"
      assert code_node["caption"] == "Enroll a namespace in Ambient Mode"
      assert code_node["content"] =~ "istio.io/dataplane-mode: ambient"

      table_node = Enum.find(eval["children"], &(&1["type"] == "table"))
      assert table_node["id"] == "overhead-table"
      assert table_node["caption"] == "Observed proxy overhead per 50-pod worker node"
      assert hd(table_node["columns"]) == %{"label" => "Dataplane Mode", "align" => "left"}
      assert length(table_node["rows"]) == 3

      chart_node = Enum.find(eval["children"], &(&1["type"] == "chart"))
      assert chart_node["id"] == "memory-chart"
      assert chart_node["chart_type"] == "bar"
      assert chart_node["unit"] == "MiB"
      assert chart_node["title"] == "Steady-State Mesh Memory per Node"
      assert [%{"name" => "Memory Usage", "points" => points}] = chart_node["series"]
      assert hd(points) == %{"label" => "Sidecar", "value" => 1280}

      fig_node = Enum.find(eval["children"], &(&1["type"] == "figure"))
      assert fig_node["id"] == "fig-topology"
      assert fig_node["src"] == nil
      assert fig_node["alt"] == "ASCII diagram of ambient mode traffic flow"
      assert fig_node["diagram"]["format"] == "ascii"
      assert fig_node["diagram"]["content"] =~ "HBONE mTLS"
      assert is_list(fig_node["caption"])

      list_node = Enum.find(rollout["children"], &(&1["type"] == "list"))
      assert list_node["ordered"] == true
      assert length(list_node["items"]) == 4

      callout_node = Enum.find(rollout["children"], &(&1["type"] == "callout"))
      assert callout_node["kind"] == "warning"
      assert callout_node["title"] == "CNI ordering requirement"
      assert [%{"type" => "text"} | _] = hd(callout_node["paragraphs"])

      quote_node = Enum.find(rollout["children"], &(&1["type"] == "quote"))
      assert quote_node["attribution"] == "Service Mesh Working Group, 2025"
      assert length(quote_node["paragraphs"]) == 1

      assert [ref] = ast["references"]
      assert ref == %{
               "id" => "ref-ambient",
               "title" => "Istio Ambient Mode Architecture",
               "authors" => "Istio Maintainers",
               "url" => "https://istio.io/latest/docs/ambient/",
               "year" => "2025",
               "note" => "Upstream architecture and threat model."
             }
    end
  end

  describe "figure element order" do
    test "accepts caption before diagram and diagram before caption" do
      xml_caption_first = """
      <document version="1.0">
        <title>Test</title>
        <section>
          <heading>H</heading>
          <figure alt="diag">
            <caption>Caption first</caption>
            <diagram format="ascii">a -> b</diagram>
          </figure>
        </section>
      </document>
      """

      xml_diagram_first = """
      <document version="1.0">
        <title>Test</title>
        <section>
          <heading>H</heading>
          <figure alt="diag">
            <diagram format="ascii">a -> b</diagram>
            <caption>Diagram first</caption>
          </figure>
        </section>
      </document>
      """

      assert {:ok, _} = Validator.validate(xml_caption_first)
      assert {:ok, _} = Validator.validate(xml_diagram_first)
    end
  end

  describe "deterministic ID assignment" do
    test "assigns identical stable IDs when ids are omitted" do
      xml = """
      <document version="1.0">
        <title>Stable IDs</title>
        <section>
          <heading>First</heading>
          <paragraph>One</paragraph>
          <paragraph>Two</paragraph>
        </section>
      </document>
      """

      assert {:ok, r1} = Validator.validate(xml)
      assert {:ok, r2} = Validator.validate(xml)
      assert r1.ast == r2.ast
      assert r1.ast["id"] == "doc-stable-ids"
      assert [sec] = r1.ast["sections"]
      assert sec["id"] == "sec-1"
      assert [p1, p2] = sec["children"]
      assert p1["id"] == "p-1"
      assert p2["id"] == "p-2"
    end
  end

  describe "security rejections" do
    test "rejects DOCTYPE and XXE entity declarations" do
      xxe = """
      <?xml version="1.0"?>
      <!DOCTYPE document [
        <!ENTITY secret SYSTEM "file:///etc/passwd">
      ]>
      <document version="1.0">
        <title>&secret;</title>
        <section><heading>H</heading></section>
      </document>
      """

      assert {:error, [err | _]} = Validator.validate(xxe)
      assert err.code == "forbidden_declaration"
    end

    test "rejects billion laughs entity expansion bomb" do
      bomb = """
      <?xml version="1.0"?>
      <!DOCTYPE lolz [
        <!ENTITY lol "lol">
        <!ENTITY lol2 "&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;&lol;">
      ]>
      <document version="1.0"><title>&lol2;</title><section><heading>H</heading></section></document>
      """

      assert {:error, [err | _]} = Validator.validate(bomb)
      assert err.code == "forbidden_declaration"
    end

    test "rejects custom entity reference without DOCTYPE" do
      xml = """
      <document version="1.0">
        <title>&custom;</title>
        <section><heading>H</heading></section>
      </document>
      """

      assert {:error, [err | _]} = Validator.validate(xml)
      assert err.code == "forbidden_entity"
    end

    test "rejects null bytes" do
      xml = "<document version=\"1.0\"><title>Hi\0</title><section><heading>H</heading></section></document>"
      assert {:error, [err | _]} = Validator.validate(xml)
      assert err.code == "null_byte"
    end

    test "rejects excessive nesting depth" do
      nested_open = String.duplicate("<section>", 40)
      nested_close = String.duplicate("</section>", 40)
      xml = "<document version=\"1.0\"><title>Deep</title>#{nested_open}<heading>H</heading>#{nested_close}</document>"
      assert {:error, [err | _]} = Validator.validate(xml)
      assert err.code == "depth_limit_exceeded"
    end

    test "rejects unsafe link schemes" do
      for bad <- ["javascript:alert(1)", "data:text/html,&lt;script&gt;", "file:///etc/passwd", "//evil.com"] do
        xml = """
        <document version="1.0">
          <title>Bad Link</title>
          <section>
            <heading>H</heading>
            <paragraph><link href="#{bad}">click</link></paragraph>
          </section>
        </document>
        """

        assert {:error, errs} = Validator.validate(xml)
        assert Enum.any?(errs, &(&1.code == "unsafe_url")), "expected unsafe_url for #{bad}"
      end
    end

    test "rejects unsafe figure src asset paths" do
      for bad <- ["../secret.png", "/etc/passwd", "https://evil.com/x.png", "a/../b.png", "a\\b.png"] do
        xml = """
        <document version="1.0">
          <title>Bad Asset</title>
          <section>
            <heading>H</heading>
            <figure src="#{bad}" alt="x"/>
          </section>
        </document>
        """

        assert {:error, errs} = Validator.validate(xml)
        assert Enum.any?(errs, &(&1.code == "unsafe_asset_path")), "expected unsafe_asset_path for #{bad}"
      end
    end

    test "rejects duplicate IDs" do
      xml = """
      <document version="1.0">
        <title>Dup IDs</title>
        <section id="dup">
          <heading>H</heading>
          <paragraph id="dup">Text</paragraph>
        </section>
      </document>
      """

      assert {:error, errs} = Validator.validate(xml)
      assert Enum.any?(errs, &(&1.code == "duplicate_id"))
    end

    test "rejects non-finite chart values" do
      for bad <- ["NaN", "Infinity", "-Inf", "abc"] do
        xml = """
        <document version="1.0">
          <title>Bad Chart</title>
          <section>
            <heading>H</heading>
            <chart type="bar">
              <series name="S"><point label="A" value="#{bad}"/></series>
            </chart>
          </section>
        </document>
        """

        assert {:error, errs} = Validator.validate(xml)
        assert Enum.any?(errs, &(&1.code == "invalid_number")), "expected invalid_number for #{bad}"
      end
    end

    test "rejects missing version or wrong version" do
      xml = "<document version=\"2.0\"><title>T</title><section><heading>H</heading></section></document>"
      assert {:error, errs} = Validator.validate(xml)
      assert Enum.any?(errs, &(&1.code == "invalid_attribute"))
    end

    test "rejects unknown elements and attributes" do
      xml = """
      <document version="1.0">
        <title>Bad</title>
        <section>
          <heading>H</heading>
          <script>alert(1)</script>
        </section>
      </document>
      """

      assert {:error, errs} = Validator.validate(xml)
      assert Enum.any?(errs, &(&1.code == "unexpected_element"))
    end

    test "rejects oversized XML payloads (> 5 MiB)" do
      big = String.duplicate("a", 5 * 1024 * 1024 + 10)
      assert {:error, [err | _]} = Validator.validate(big)
      assert err.code == "size_limit_exceeded"
    end

    test "accepts multibyte UTF-8 characters including em-dash, curly quotes, accents, and emoji" do
      xml = """
      <?xml version="1.0" encoding="UTF-8"?>
      <document version="1.0">
        <title>Architecture — Café Notes 🚀</title>
        <section>
          <heading>Overview</heading>
          <paragraph>Use “ambient mode” — it removes sidecars &amp; lowers overhead.</paragraph>
        </section>
      </document>
      """

      assert {:ok, %{ast: ast}} = Validator.validate(xml)
      assert ast["title"] == "Architecture — Café Notes 🚀"
    end
  end
end
