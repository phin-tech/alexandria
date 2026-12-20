defmodule Alexandria.CollaborationTest do
  use Alexandria.DataCase, async: false

  @moduletag :db

  alias Alexandria.{Accounts, Annotations, Documents, Publishing}

  @example_path Path.expand("../../../spec/examples/istio-migration.xml", __DIR__)

  setup do
    old_renderer = Application.get_env(:alexandria, :renderer_adapter)
    Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)

    tmp_dir = Path.join(System.tmp_dir!(), "alex_collab_test_#{System.unique_integer([:positive])}")
    old_storage = Application.get_env(:alexandria, :storage_dir)
    Application.put_env(:alexandria, :storage_dir, tmp_dir)

    on_exit(fn ->
      File.rm_rf!(tmp_dir)
      if old_renderer, do: Application.put_env(:alexandria, :renderer_adapter, old_renderer)
      if old_storage, do: Application.put_env(:alexandria, :storage_dir, old_storage)
    end)

    {:ok, author} = Accounts.register_user(%{email: "author@example.com", password: "password123"})
    {:ok, editor} = Accounts.register_user(%{email: "editor@example.com", password: "password123"})
    {:ok, commenter} = Accounts.register_user(%{email: "commenter@example.com", password: "password123"})
    {:ok, viewer} = Accounts.register_user(%{email: "viewer@example.com", password: "password123"})
    {:ok, outsider} = Accounts.register_user(%{email: "outsider@example.com", password: "password123"})

    xml = File.read!(@example_path)

    {:ok, %{document: doc, version: v1}} =
      Publishing.publish_new(author, %{"xml" => xml, "visibility" => "private"})

    {:ok,
     author: author,
     editor: editor,
     commenter: commenter,
     viewer: viewer,
     outsider: outsider,
     doc: doc,
     v1: v1,
     xml: xml}
  end

  test "enforces full author/editor/commenter/viewer role matrix", %{
    author: author,
    editor: editor,
    commenter: commenter,
    viewer: viewer,
    outsider: outsider,
    doc: doc,
    xml: xml
  } do
    # Outsider cannot see private doc
    assert Documents.role_for(outsider, doc) == nil
    refute Documents.can_read?(outsider, doc)
    refute outsider |> Documents.list_accessible() |> Enum.any?(&(&1.id == doc.id))

    # Non-authors cannot manage collaborators
    assert {:error, :forbidden} =
             Documents.upsert_collaborator(outsider, doc, %{"email" => viewer.email, "role" => "viewer"})

    # Owner cannot be modified or removed
    assert {:error, :cannot_modify_owner} =
             Documents.upsert_collaborator(author, doc, %{"email" => author.email, "role" => "viewer"})

    assert {:error, :cannot_remove_owner} = Documents.remove_collaborator(author, doc, author.id)

    # Grant roles
    assert {:ok, _} = Documents.upsert_collaborator(author, doc, %{"email" => editor.email, "role" => "editor"})
    assert {:ok, _} = Documents.upsert_collaborator(author, doc, %{"email" => commenter.email, "role" => "commenter"})
    assert {:ok, _} = Documents.upsert_collaborator(author, doc, %{"email" => viewer.email, "role" => "viewer"})

    # Private doc now appears in every collaborator's library
    for u <- [editor, commenter, viewer] do
      assert u |> Documents.list_accessible() |> Enum.any?(&(&1.id == doc.id))
      assert Documents.can_read?(u, doc)
    end

    # Capability matrix
    assert Documents.can_manage?(author, doc)
    assert Documents.can_edit?(author, doc)
    assert Documents.can_comment?(author, doc)

    refute Documents.can_manage?(editor, doc)
    assert Documents.can_edit?(editor, doc)
    assert Documents.can_comment?(editor, doc)

    refute Documents.can_manage?(commenter, doc)
    refute Documents.can_edit?(commenter, doc)
    assert Documents.can_comment?(commenter, doc)

    refute Documents.can_manage?(viewer, doc)
    refute Documents.can_edit?(viewer, doc)
    refute Documents.can_comment?(viewer, doc)

    # Viewer cannot annotate
    assert {:error, :forbidden} =
             Annotations.create(viewer, doc, %{"node_id" => "overview", "kind" => "comment", "body" => "Nope"})

    # Commenter can annotate, cannot review, cannot publish new version
    assert {:ok, prop} =
             Annotations.create(commenter, doc, %{
               "node_id" => "overview",
               "kind" => "footnote",
               "body" => "Helpful context"
             })

    assert {:error, :forbidden} = Annotations.review(commenter, doc, prop, %{"status" => "accepted"})
    assert {:error, :forbidden} = Publishing.publish_version(commenter, doc, %{"xml" => xml})

    # Editor can review & publish new version, cannot manage collaborators
    assert {:ok, _} = Annotations.review(editor, doc, prop, %{"status" => "accepted"})

    assert {:ok, %{document: doc2, version: v2}} =
             Publishing.publish_version(editor, doc, %{"xml" => xml})

    assert doc2.latest_version == 2
    assert v2.version == 2

    assert {:error, :forbidden} =
             Documents.upsert_collaborator(editor, doc, %{"email" => outsider.email, "role" => "viewer"})

    assert {:error, :forbidden} = Documents.remove_collaborator(editor, doc, viewer.id)

    # Shared document grants implicit viewer, while explicit higher role wins
    assert {:ok, shared_doc} = Documents.update_visibility(doc2, "shared")
    assert Documents.role_for(nil, shared_doc) == :viewer
    assert Documents.role_for(outsider, shared_doc) == :viewer
    assert Documents.role_for(commenter, shared_doc) == :commenter
    assert Documents.role_for(editor, shared_doc) == :editor
    assert Documents.role_for(author, shared_doc) == :author
  end

  test "full V2 flow: propose -> review -> incorporate into immutable v2 leaving v1 untouched", %{
    author: author,
    editor: editor,
    commenter: commenter,
    doc: doc,
    v1: v1
  } do
    {:ok, _} = Documents.upsert_collaborator(author, doc, %{"email" => editor.email, "role" => "editor"})
    {:ok, _} = Documents.upsert_collaborator(author, doc, %{"email" => commenter.email, "role" => "commenter"})

    {:ok, def_prop} =
      Annotations.create(commenter, doc, %{
        "node_id" => "ambient-mode",
        "kind" => "definition",
        "term" => "ztunnel",
        "body" => "Original ztunnel meaning.",
        "anchor_quote" => "ztunnel for secure transport",
        "origin" => %{"agent" => "reader-bot", "model" => "test-llm", "ignored_key" => "nope"}
      })

    assert def_prop.origin == %{"agent" => "reader-bot", "model" => "test-llm"}

    {:ok, note_prop} =
      Annotations.create(commenter, doc, %{
        "node_id" => "overview",
        "kind" => "footnote",
        "title" => "Operational Footnote",
        "body" => "Requires compatible CNI plugin & <safe> escaping."
      })

    {:ok, rejected_prop} =
      Annotations.create(commenter, doc, %{
        "node_id" => "overview",
        "kind" => "footnote",
        "title" => "Rejected Note",
        "body" => "SHOULD NOT BE INCORPORATED"
      })

    # Review: revise definition, accept footnote, reject third proposal
    assert {:ok, _} =
             Annotations.review(editor, doc, def_prop, %{
               "status" => "revised",
               "resolution_body" => "Zero-trust node-level L4 proxy in Istio Ambient Mode.",
               "reviewer_note" => "Tightened wording."
             })

    assert {:ok, _} = Annotations.review(author, doc, note_prop, %{"status" => "accepted"})
    assert {:ok, _} = Annotations.review(author, doc, rejected_prop, %{"status" => "rejected"})

    # Incorporate into v2
    assert {:ok, %{document: doc2, version: v2, manifest: manifest, incorporated: applied}} =
             Publishing.incorporate_proposals(editor, doc)

    assert doc2.latest_version == 2
    assert v2.version == 2
    assert length(applied) == 2
    assert length(manifest["context"]) >= 2

    # v1 remains untouched
    assert {:ok, v1_xml} = Documents.read_artifact(v1.xml_key)
    refute v1_xml =~ "Zero-trust node-level L4 proxy"
    refute v1_xml =~ "Operational Footnote"

    # v2 includes revised definition & escaped footnote, excludes rejected proposal
    assert {:ok, v2_xml} = Documents.read_artifact(v2.xml_key)
    assert v2_xml =~ "Zero-trust node-level L4 proxy in Istio Ambient Mode."
    refute v2_xml =~ "Original ztunnel meaning."
    assert v2_xml =~ "Operational Footnote"
    assert v2_xml =~ "&lt;safe&gt;"
    refute v2_xml =~ "SHOULD NOT BE INCORPORATED"

    # Stamped incorporated_version
    assert Annotations.get(doc2, def_prop.id).incorporated_version == 2
    assert Annotations.get(doc2, note_prop.id).incorporated_version == 2
    assert is_nil(Annotations.get(doc2, rejected_prop.id).incorporated_version)

    # Second incorporate finds nothing left
    assert {:error, :no_proposals} = Publishing.incorporate_proposals(author, doc2)
  end
end
