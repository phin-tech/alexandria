defmodule Alexandria.CollaborationV3Test do
  use Alexandria.DataCase, async: false

  @moduletag :db

  alias Alexandria.{Accounts, Annotations, Collaboration, Documents, Publishing}

  @example_path Path.expand("../../../spec/examples/istio-migration.xml", __DIR__)

  setup do
    old_renderer = Application.get_env(:alexandria, :renderer_adapter)
    Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)

    tmp_dir = Path.join(System.tmp_dir!(), "alex_v3_test_#{System.unique_integer([:positive])}")
    old_storage = Application.get_env(:alexandria, :storage_dir)
    Application.put_env(:alexandria, :storage_dir, tmp_dir)

    on_exit(fn ->
      File.rm_rf!(tmp_dir)
      if old_renderer, do: Application.put_env(:alexandria, :renderer_adapter, old_renderer)
      if old_storage, do: Application.put_env(:alexandria, :storage_dir, old_storage)
    end)

    {:ok, author} = Accounts.register_user(%{email: "v3_author@example.com", password: "password123"})
    {:ok, editor} = Accounts.register_user(%{email: "v3_editor@example.com", password: "password123"})
    {:ok, viewer} = Accounts.register_user(%{email: "v3_viewer@example.com", password: "password123"})

    {:ok, %{document: doc, version: v1}} =
      Publishing.publish_new(author, %{"xml" => File.read!(@example_path), "visibility" => "shared"})

    {:ok, _} = Documents.upsert_collaborator(author, doc, %{"email" => editor.email, "role" => "editor"})
    {:ok, _} = Documents.upsert_collaborator(author, doc, %{"email" => viewer.email, "role" => "viewer"})

    {:ok, author: author, editor: editor, viewer: viewer, doc: doc, v1: v1}
  end

  test "enforces edit role, syncs human+agent ops, preserves annotation node IDs, and publishes v2", %{
    author: author,
    editor: editor,
    viewer: viewer,
    doc: doc,
    v1: v1
  } do
    # Viewer can read draft but cannot edit or publish
    assert {:ok, draft0} = Collaboration.get_draft(viewer, doc)
    assert draft0.valid == true
    assert {:error, :forbidden} = Collaboration.apply_op(viewer, doc, %{"op" => "insert_block", "block_type" => "paragraph", "text" => "nope"})
    assert {:error, :forbidden} = Collaboration.publish_draft(viewer, doc)

    # Create annotation anchored to ambient-mode before collaborative editing
    {:ok, ann} = Annotations.create(viewer |> then(fn _ -> author end), doc, %{
      "node_id" => "ambient-mode",
      "kind" => "comment",
      "body" => "Keep this anchor across V3 edits"
    })

    # Human editor inserts a new callout + agent updates title
    assert {:ok, draft1} = Collaboration.apply_op(editor, doc, %{
      "op" => "insert_block",
      "block_type" => "callout",
      "parent_id" => "rollout",
      "text" => "Canary cluster verified via Grove CRDT draft.",
      "props" => %{"kind" => "tip", "title" => "V3 Live Edit"}
    })
    assert draft1.revision == 1

    assert {:ok, draft2} = Collaboration.apply_op(author, doc, %{
      "op" => "update_props",
      "node_id" => "__document__",
      "props" => %{"title" => "Istio Migration Proposal (V3 Collaborative)"}
    }, %{agent: "draft-agent"})
    assert draft2.revision == 2
    assert draft2.valid == true

    # Publish draft -> immutable v2; v1 untouched; annotation node ID still intact
    assert {:ok, %{document: doc2, version: v2}} = Collaboration.publish_draft(editor, doc)
    assert doc2.latest_version == 2
    assert v2.version == 2
    assert v2.title == "Istio Migration Proposal (V3 Collaborative)"

    assert {:ok, v1_xml} = Documents.read_artifact(v1.xml_key)
    assert v1_xml =~ "<title>Istio Migration Proposal</title>"
    assert {:ok, v2_xml} = Documents.read_artifact(v2.xml_key)
    assert v2_xml =~ "Canary cluster verified via Grove CRDT draft."
    assert v2_xml =~ ~s(id="ambient-mode")
    assert Annotations.get(doc2, ann.id).node_id == "ambient-mode"
  end
end
