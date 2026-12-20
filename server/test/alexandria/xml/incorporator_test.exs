defmodule Alexandria.XML.IncorporatorTest do
  use ExUnit.Case, async: true

  alias Alexandria.XML.{Incorporator, Validator}

  @example_path Path.expand("../../../../spec/examples/istio-migration.xml", __DIR__)

  describe "escape_xml/1" do
    test "escapes XML special characters and strips invalid control chars" do
      raw = "<script>alert('xss' & \"1\")</script>" <> <<0, 7, 11>> <> " ok\tline\n"
      escaped = Incorporator.escape_xml(raw)

      assert escaped ==
               "&lt;script&gt;alert(&apos;xss&apos; &amp; &quot;1&quot;)&lt;/script&gt; ok\tline\n"
    end
  end

  describe "apply_proposals/2" do
    test "inserts safely escaped definition and footnote proposals and passes Validator.validate/1" do
      xml = File.read!(@example_path)

      proposals = [
        %{
          id: "11111111-aaaa-bbbb-cccc-000000000001",
          kind: "definition",
          node_id: "ambient-mode",
          term: "mTLS & <tunnel>",
          body: "Mutual TLS with <script>alert(1)</script> & \"quotes\" and 'apos'." <> <<0, 8>>
        },
        %{
          id: "22222222-aaaa-bbbb-cccc-000000000002",
          kind: "footnote",
          node_id: "nonexistent-node-id",
          title: "Ops note <important>",
          body: "Verified on kernel 6.x."
        },
        %{
          id: "33333333-aaaa-bbbb-cccc-000000000003",
          kind: "revision",
          node_id: "overview",
          title: "Clarification",
          body: "Original text",
          resolution_title: "Updated Clarification",
          resolution_body: "Revised safe explanation."
        },
        %{
          id: "44444444-aaaa-bbbb-cccc-000000000004",
          kind: "comment",
          node_id: "overview",
          body: "Comments should NOT be incorporated into XML."
        }
      ]

      assert {:ok, updated_xml, applied} = Incorporator.apply_proposals(xml, proposals)
      assert length(applied) == 3

      # Escaping prevents raw script/tag injection
      refute updated_xml =~ "<script>"
      assert updated_xml =~ "&lt;script&gt;alert(1)&lt;/script&gt;"
      assert updated_xml =~ "&lt;tunnel&gt;"
      assert updated_xml =~ "Updated Clarification"
      assert updated_xml =~ "Revised safe explanation."
      refute updated_xml =~ "Comments should NOT be incorporated"

      # Check full XML schema validity
      assert {:ok, validated} = Validator.validate(updated_xml)
      assert is_map(validated.ast)

      def_entry = Enum.find(applied, &(&1.kind == "definition"))
      assert def_entry.section_id == "overview"
      assert String.starts_with?(def_entry.inserted_id, "def-prop-")

      note_entry = Enum.find(applied, &(&1.kind == "footnote"))
      assert String.starts_with?(note_entry.inserted_id, "note-prop-")
    end

    test "avoids colliding with existing IDs in XML" do
      xml = """
      <document version="1.0">
        <title>Collision Test</title>
        <section id="intro">
          <heading>Intro</heading>
          <definition id="def-prop-abc12345">
            <term>Existing</term>
            <meaning>Already present.</meaning>
          </definition>
        </section>
      </document>
      """

      proposals = [
        %{
          id: "abc12345-0000-0000-0000-000000000000",
          kind: "definition",
          node_id: "intro",
          term: "New term",
          body: "Should get unique ID."
        }
      ]

      assert {:ok, updated_xml, [entry]} = Incorporator.apply_proposals(xml, proposals)
      assert entry.inserted_id == "def-prop-abc12345-2"
      assert {:ok, _} = Validator.validate(updated_xml)
    end
  end
end
