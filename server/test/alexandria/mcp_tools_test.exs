defmodule Alexandria.MCPToolsTest do
  use AlexandriaWeb.DocumentCase, async: false

  alias Alexandria.{Accounts, Annotations, Documents, Glossary}
  alias Alexandria.MCPServer.Tools

  defp call(tool, user, params, auth \\ :bearer) do
    frame = %Anubis.Server.Frame{assigns: %{current_user: user, auth_method: auth}}
    {:reply, resp, _} = tool.execute(params, frame)
    [%{"text" => text}] = resp.content
    {if(resp.isError, do: :error, else: :ok), Jason.decode!(text)}
  end

  test "writing tools need a bearer token and a sufficient role", %{owner: owner, doc: doc} do
    viewer = member(owner, doc, "viewer")

    for {tool, params} <- [
          {Tools.ApplyEdit, %{action: "set_meta", field: "title", value: "X"}},
          {Tools.ProposeSuggestion, %{node_id: "p1", body: "X"}},
          {Tools.AddDefinition, %{node_id: "p1", term: "T", definition: "D"}},
          {Tools.AddFootnote, %{node_id: "p1", body: "X"}},
          {Tools.RestoreVersion, %{version: 1}},
          {Tools.CreateSubpage, %{title: "X"}}
        ] do
      params = Map.put(params, if(tool == Tools.CreateSubpage, do: :parent_document_id, else: :document_id), doc.id)
      assert {:error, %{"error" => "unauthorized"}} = call(tool, owner, params, :session), inspect(tool)
      assert {:error, %{"error" => "forbidden"}} = call(tool, viewer, params), inspect(tool)
    end

    assert {:error, %{"error" => "unauthorized"}} = call(Tools.ForkDocument, owner, %{document_id: doc.id}, :session)
    assert {:error, %{"error" => "unauthorized"}} = call(Tools.ProposeGlobalDefinition, owner, %{term: "T1", definition: "D"}, :session)
    assert Annotations.list(doc, %{}) == []
  end

  test "reading tools hide private documents and mark content as untrusted", %{owner: owner, doc: doc} do
    stranger = user("stranger@example.com")

    for {tool, params} <- [
          {Tools.GetDocument, %{}},
          {Tools.ListVersions, %{}},
          {Tools.ListAnnotations, %{}},
          {Tools.ListBacklinks, %{}},
          {Tools.DiffVersions, %{from_version: 1, to_version: 1}}
        ] do
      params = Map.put(params, :document_id, doc.id)
      assert {:error, %{"error" => "forbidden"}} = call(tool, stranger, params), inspect(tool)
      assert {:ok, %{"trust" => "untrusted_document_data"}} = call(tool, owner, params), inspect(tool)
      assert {:error, %{"error" => "not_found"}} = call(tool, owner, %{params | document_id: "nope"}), inspect(tool)
      assert {:error, %{"error" => "missing_document_id"}} = call(tool, owner, Map.delete(params, :document_id)), inspect(tool)
    end

    assert {:ok, listed} = call(Tools.ListDocuments, stranger, %{})
    refute inspect(listed) =~ doc.id
  end

  test "proposals are stored as open, agent-authored annotations and broadcast", %{owner: owner, doc: doc} do
    Phoenix.PubSub.subscribe(Alexandria.PubSub, Alexandria.YDoc.topic(doc))
    at = %{document_id: doc.id, node_id: "p1"}

    for {tool, params, kind, agent} <- [
          {Tools.ProposeSuggestion, %{body: "Better"}, "revision", "mcp-agent"},
          {Tools.AddDefinition, %{term: "mTLS", definition: "Mutual TLS", agent_name: "pi"}, "definition", "pi"},
          {Tools.AddFootnote, %{body: "Caveat", title: "Note"}, "footnote", "mcp-agent"}
        ] do
      assert {:ok, %{"annotation" => %{"id" => id, "kind" => ^kind, "status" => "open"}}} = call(tool, owner, Map.merge(at, params))
      assert %{origin: %{"agent" => ^agent}} = Annotations.get(doc, id)
      doc_id = doc.id
      assert_receive {:annotations_updated, ^doc_id}
    end

    # The definition is anchored to its own term unless a quote is given.
    assert Enum.any?(Annotations.list(doc, %{}), &(&1.kind == "definition" and &1.anchor_quote == "mTLS"))

    for {tool, params} <- [{Tools.ProposeSuggestion, %{body: ""}}, {Tools.AddDefinition, %{term: "", definition: ""}}, {Tools.AddFootnote, %{body: ""}}] do
      assert {:error, %{"error" => "validation_failed"}} = call(tool, owner, Map.merge(at, params))
    end
  end

  test "apply_edit changes the live draft and names what went wrong", %{owner: owner, doc: doc} do
    edit = &call(Tools.ApplyEdit, owner, Map.put(&1, :document_id, doc.id))

    assert {:ok, %{"edit" => %{"action" => "insert_paragraph", "agent" => "pi"}}} = edit.(%{action: "insert_paragraph", node_id: "new", text: "Hi", agent_name: "pi"})
    assert {:ok, _} = edit.(%{action: "replace_node_text", node_id: "new", text: "Bye"})
    assert {:ok, _} = edit.(%{action: "set_meta", field: "title", value: "Renamed"})
    assert {:error, %{"error" => "node_not_found"}} = edit.(%{action: "replace_node_text", node_id: "missing", text: "X"})
    assert {:error, %{"error" => "invalid_edit"}} = edit.(%{action: "replace_node_text"})
  end

  test "versions can be compared, restored and forked", %{owner: owner, doc: doc} do
    publish_v2(owner, doc)
    assert {:ok, %{"data" => %{"identical" => false, "unified_diff" => diff}}} = call(Tools.DiffVersions, owner, %{document_id: doc.id, from_version: 1, to_version: 2})
    assert diff =~ "+++ v2"
    assert {:error, %{"error" => "not_found"}} = call(Tools.DiffVersions, owner, %{document_id: doc.id, from_version: 1, to_version: 9})

    assert {:ok, %{"version" => %{"version" => 3}}} = call(Tools.RestoreVersion, owner, %{document_id: doc.id, version: 1})
    assert {:error, _} = call(Tools.RestoreVersion, owner, %{document_id: doc.id, version: 9})

    assert {:ok, %{"document" => %{"id" => copy}}} = call(Tools.ForkDocument, owner, %{document_id: doc.id, folder: "Copies"})
    assert %{folder: "Copies", visibility: "private"} = Documents.get_document(copy)
  end

  test "publishing tools and annotation review", %{owner: owner, doc: doc} do
    assert {:ok, %{"document" => %{"id" => _}}} = call(Tools.PublishMarkdown, owner, %{markdown: "# T\n\nText"})
    assert {:ok, %{"document" => %{"id" => _}}} = call(Tools.PublishHtml, owner, %{html: "<!DOCTYPE html><html><head><title>R</title></head><body>x</body></html>"})
    assert {:error, %{"error" => "validation_failed"}} = call(Tools.Publish, owner, %{xml: "<nope/>"})

    assert {:ok, created} = call(Tools.CreateAnnotation, owner, %{document_id: doc.id, node_id: "p1", kind: "definition", term: "mTLS", body: "Mutual TLS"})
    id = created["annotation"]["id"]
    assert {:ok, _} = call(Tools.ReviewAnnotation, owner, %{document_id: doc.id, annotation_id: id, status: "accepted"})
    assert Annotations.get(doc, id).status == "accepted"
    assert {:ok, _} = call(Tools.IncorporateProposals, owner, %{document_id: doc.id})
    assert Documents.get_document(doc.id).latest_version == 2
  end

  test "subpages sit under the root document and inherit its settings", %{owner: owner, doc: doc} do
    {:ok, doc} = Documents.update_metadata(doc, %{folder: "RFCs"})
    assert {:ok, %{"document" => %{"id" => child}}} = call(Tools.CreateSubpage, owner, %{parent_document_id: doc.id, title: " Notes "})
    assert %{title: "Notes", folder: "RFCs", parent_document_id: parent} = Documents.get_document(child)
    assert parent == doc.id

    # A subpage of a subpage becomes its sibling.
    assert {:ok, %{"document" => %{"id" => second}}} = call(Tools.CreateSubpage, owner, %{parent_document_id: child, title: "More", markdown: "# More\n\nText"})
    assert Documents.get_document(second).parent_document_id == doc.id
  end

  describe "propose_global_definition" do
    defp propose(user, params), do: call(Tools.ProposeGlobalDefinition, user, Map.merge(%{term: "mTLS", definition: "Mutual TLS"}, params))

    setup %{owner: owner} do
      {:ok, owner} = Accounts.set_admin(owner, false)
      {:ok, owner: owner}
    end

    test "an editor of a direct-mode document is approved at once", %{owner: owner, doc: doc} do
      {:ok, _} = Documents.update_review_mode(doc, "direct")
      assert {:ok, %{"approval_required" => false}} = propose(owner, %{document_id: doc.id})
      assert {:ok, %{"terms" => [%{"term" => "mTLS"}]}} = call(Tools.ListGlobalGlossary, owner, %{})
    end

    test "everything else waits for approval", %{owner: owner, doc: doc} do
      {:ok, _} = Documents.update_review_mode(doc, "review")
      assert {:ok, %{"approval_required" => true}} = propose(owner, %{document_id: doc.id})
      assert {:ok, %{"approval_required" => true}} = propose(owner, %{term: "SLO"})
      assert {:ok, %{"approval_required" => true}} = propose(user("s@example.com"), %{term: "SLA", document_id: doc.id})
      assert {:ok, %{"terms" => []}} = call(Tools.ListGlobalGlossary, owner, %{})
    end

    test "an admin needs no document", %{owner: owner} do
      {:ok, admin} = Accounts.set_admin(owner, true)
      assert {:ok, %{"approval_required" => false}} = propose(admin, %{})
    end

    test "an approved term cannot be taken over, and input is checked", %{owner: owner, doc: doc} do
      {:ok, _} = Documents.update_review_mode(doc, "direct")
      {:ok, _} = propose(owner, %{document_id: doc.id})

      other = user("other@example.com")
      {:ok, %{document: theirs}} = Alexandria.Publishing.publish_new(other, %{"xml" => xml("Theirs")})
      {:ok, _} = Documents.update_review_mode(theirs, "direct")
      assert {:error, %{"error" => "forbidden"}} = propose(other, %{definition: "Hijack", document_id: theirs.id})
      assert Glossary.get_by_term("mTLS").definition == "Mutual TLS"

      assert {:error, %{"error" => "validation_failed"}} = propose(owner, %{term: "", definition: ""})
    end
  end
end
