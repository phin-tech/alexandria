defmodule Alexandria.NewFeaturesTest do
  use ExUnit.Case, async: true

  alias Alexandria.{Diff, Export.Docx, Notifications}
  alias Alexandria.XML.Validator

  describe "Alexandria.Diff" do
    test "computes line-level Myers diff, stats, and unified format" do
      old_src = "line 1\nline 2\nline 3"
      new_src = "line 1\nline two\nline 3\nline 4"

      diff = Diff.diff_texts(old_src, new_src)

      refute diff.identical
      assert diff.stats == %{added: 2, removed: 1, unchanged: 2}

      unified = Diff.to_unified(diff, "v1", "v2")
      assert unified =~ "--- v1"
      assert unified =~ "+++ v2"
      assert unified =~ "-line 2"
      assert unified =~ "+line two"
      assert unified =~ "+line 4"
    end

    test "reports identical texts" do
      diff = Diff.diff_texts("same\ntext", "same\ntext")
      assert diff.identical
      assert diff.stats == %{added: 0, removed: 0, unchanged: 2}
    end
  end

  describe "Alexandria.Export.Docx" do
    test "generates a valid OOXML zip archive with expected parts" do
      ast = %{
        "title" => "Architecture Proposal",
        "subtitle" => "Migration Plan",
        "summary" => [%{"type" => "text", "text" => "Executive summary."}],
        "sections" => [
          %{
            "type" => "section",
            "id" => "sec-1",
            "heading" => "Overview",
            "children" => [
              %{
                "type" => "paragraph",
                "id" => "p-1",
                "children" => [
                  %{"type" => "text", "text" => "Hello "},
                  %{"type" => "strong", "children" => [%{"type" => "text", "text" => "world"}]},
                  %{"type" => "text", "text" => " & <friends>."}
                ]
              },
              %{"type" => "math", "id" => "m-1", "content" => "E = mc^2", "caption" => "Mass-energy"}
            ]
          }
        ],
        "references" => [
          %{"id" => "ref-1", "title" => "Primary Spec", "year" => "2026", "url" => "https://example.com"}
        ]
      }

      assert {:ok, bytes} = Docx.from_ast(ast)
      assert is_binary(bytes)

      {:ok, entries} = :zip.extract(bytes, [:memory])
      names = Enum.map(entries, fn {n, _} -> to_string(n) end)

      assert "[Content_Types].xml" in names
      assert "_rels/.rels" in names
      assert "word/document.xml" in names
      assert "word/styles.xml" in names

      {_, doc_xml} = Enum.find(entries, fn {n, _} -> to_string(n) == "word/document.xml" end)
      assert doc_xml =~ "Architecture Proposal"
      assert doc_xml =~ "E = mc^2"
      assert doc_xml =~ "&amp; &lt;friends&gt;"
    end
  end

  describe "Alexandria.Notifications" do
    test "detects @agent mentions case-insensitively" do
      assert Notifications.agent_mention?("@agent please simplify this paragraph")
      assert Notifications.agent_mention?("Can @AGENT clarify this?")
      refute Notifications.agent_mention?("email user@agent.example")
      refute Notifications.agent_mention?("regular comment")
    end

    test "validates webhook URLs safely" do
      assert Notifications.valid_webhook_url?(nil)
      assert Notifications.valid_webhook_url?("")
      assert Notifications.valid_webhook_url?("https://hooks.example.com/alex")
      assert Notifications.valid_webhook_url?("http://localhost:8080/hook")
      refute Notifications.valid_webhook_url?("http://internal.example.com/hook")
      refute Notifications.valid_webhook_url?("javascript:alert(1)")
    end
  end

  describe "XML schema extensions (charts + math)" do
    test "validates area, pie, scatter charts and math blocks + inline-math" do
      xml = """
      <document version="1.0">
        <title>Extended Primitives</title>
        <section id="sec-1">
          <heading>Charts and Math</heading>
          <paragraph id="p-1">Inline formula <inline-math>a^2 + b^2 = c^2</inline-math> works.</paragraph>
          <math id="m-1" caption="Gaussian">f(x) = e^{-x^2}</math>
          <chart id="c-pie" type="pie" unit="%">
            <title>Share</title>
            <series name="Q4">
              <point label="A" value="60"/>
              <point label="B" value="40"/>
            </series>
          </chart>
          <chart id="c-area" type="area">
            <series name="Trend">
              <point label="W1" value="10"/>
              <point label="W2" value="25"/>
            </series>
          </chart>
          <chart id="c-scatter" type="scatter">
            <series name="Samples">
              <point label="S1" value="3.5"/>
              <point label="S2" value="7.2"/>
            </series>
          </chart>
        </section>
      </document>
      """

      assert {:ok, res} = Validator.validate(xml)
      types = res.ast["sections"] |> hd() |> Map.fetch!("children") |> Enum.map(& &1["type"])
      assert types == ["paragraph", "math", "chart", "chart", "chart"]
    end
  end
end
