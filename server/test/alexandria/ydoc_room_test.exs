defmodule Alexandria.YDocRoomTest do
  use Alexandria.DataCase, async: false

  @moduletag :db

  import Ecto.Query

  alias Alexandria.{Accounts, Annotations, Publishing, Repo, YDoc}
  alias Alexandria.Collaboration.{DocumentDraft, DocumentYDocUpdate}
  alias AlexandriaWeb.API.Presenters

  @example_path Path.expand("../../../spec/examples/istio-migration.xml", __DIR__)

  setup do
    old_renderer = Application.get_env(:alexandria, :renderer_adapter)
    Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)

    tmp_dir = Path.join(System.tmp_dir!(), "alex_ydoc_test_#{System.unique_integer([:positive])}")
    old_storage = Application.get_env(:alexandria, :storage_dir)
    Application.put_env(:alexandria, :storage_dir, tmp_dir)

    {:ok, author} = Accounts.register_user(%{email: "ydoc_author@example.com", password: "password123"})

    {:ok, %{document: doc}} =
      Publishing.publish_new(author, %{"xml" => File.read!(@example_path), "visibility" => "shared"})

    on_exit(fn ->
      stop_room(doc.id)
      File.rm_rf!(tmp_dir)
      if old_renderer, do: Application.put_env(:alexandria, :renderer_adapter, old_renderer)
      if old_storage, do: Application.put_env(:alexandria, :storage_dir, old_storage)
    end)

    {:ok, author: author, doc: doc}
  end

  defp stop_room(doc_id) do
    case Registry.lookup(Alexandria.YDocRegistry, doc_id) do
      [{pid, _}] ->
        ref = Process.monitor(pid)
        _ = DynamicSupervisor.terminate_child(Alexandria.YDocSupervisor, pid)

        receive do
          {:DOWN, ^ref, :process, ^pid, _} -> :ok
        after
          1_000 -> Process.demonitor(ref, [:flush])
        end

        wait_unregistered(doc_id, 50)

      [] ->
        :ok
    end
  end

  defp wait_unregistered(_doc_id, 0), do: :ok

  defp wait_unregistered(doc_id, tries) do
    case Registry.lookup(Alexandria.YDocRegistry, doc_id) do
      [] ->
        :ok

      _ ->
        Process.sleep(10)
        wait_unregistered(doc_id, tries - 1)
    end
  end

  defp make_update(text_to_insert, base_state \\ nil) do
    client_doc = Yex.Doc.new()
    if is_binary(base_state), do: :ok = Yex.apply_update(client_doc, base_state)

    before_sv = Yex.encode_state_vector!(client_doc)
    frag = Yex.Doc.get_text(client_doc, "body")
    Yex.Text.insert(frag, Yex.Text.length(frag), text_to_insert)
    Yex.encode_state_as_update!(client_doc, before_sv)
  end

  defp read_body(doc_id) do
    {:ok, ydoc} = YDoc.get_doc(doc_id)
    ydoc |> Yex.Doc.get_text("body") |> Yex.Text.to_string()
  end

  test "persists client updates, replays on restart, and compacts cleanly", %{author: author, doc: doc} do
    u1 = make_update("Hello ")
    assert :ok = YDoc.apply_client_update(doc.id, u1, author)
    {:ok, s1} = YDoc.encode_state_as_update(doc.id)
    u2 = make_update("Alexandria!", s1)
    assert :ok = YDoc.apply_client_update(doc.id, u2, author)

    assert read_body(doc.id) == "Hello Alexandria!"

    rows =
      from(u in DocumentYDocUpdate, where: u.document_id == ^doc.id)
      |> Repo.all()

    assert length(rows) == 2
    assert Enum.all?(rows, &(&1.author_id == author.id))

    # Restart room and verify replay from append-only update rows
    stop_room(doc.id)
    assert read_body(doc.id) == "Hello Alexandria!"

    # Explicit compaction folds rows into document_drafts.ydoc_state and prunes them
    assert :ok = YDoc.compact(doc.id)
    assert Repo.aggregate(from(u in DocumentYDocUpdate, where: u.document_id == ^doc.id), :count) == 0

    draft = Repo.get_by!(DocumentDraft, document_id: doc.id)
    assert is_binary(draft.ydoc_state)
    assert byte_size(draft.ydoc_state) > 0

    # Apply one more update after compaction and verify snapshot + delta replay on restart
    {:ok, s2} = YDoc.encode_state_as_update(doc.id)
    u3 = make_update(" 🚀", s2)
    assert :ok = YDoc.apply_client_update(doc.id, u3, author)
    assert Repo.aggregate(from(u in DocumentYDocUpdate, where: u.document_id == ^doc.id), :count) == 1

    stop_room(doc.id)
    assert read_body(doc.id) == "Hello Alexandria! 🚀"

    # Verify state vector & diff APIs
    {:ok, empty_sv} = Yex.encode_state_vector(Yex.Doc.new())
    {:ok, full_diff} = YDoc.encode_diff(doc.id, empty_sv)
    replica = Yex.Doc.new()
    assert :ok = Yex.apply_update(replica, full_diff)
    assert replica |> Yex.Doc.get_text("body") |> Yex.Text.to_string() == "Hello Alexandria! 🚀"
  end

  test "rejects corrupt updates and oversized frames without persisting", %{author: author, doc: doc} do
    assert {:error, {:invalid_update, _}} = YDoc.apply_client_update(doc.id, <<255, 255, 255, 1>>, author)
    assert Repo.aggregate(from(u in DocumentYDocUpdate, where: u.document_id == ^doc.id), :count) == 0

    huge = :binary.copy(<<0>>, YDoc.max_frame_bytes() + 1)
    assert {:error, :payload_too_large} = YDoc.apply_client_update(doc.id, huge, author)
    assert Repo.aggregate(from(u in DocumentYDocUpdate, where: u.document_id == ^doc.id), :count) == 0
  end

  test "debounced auto-compaction runs after 50 updates", %{author: author, doc: doc} do
    for i <- 1..50 do
      {:ok, current} = YDoc.encode_state_as_update(doc.id)
      u = make_update("x", current)
      assert :ok = YDoc.apply_client_update(doc.id, u, author)
      _ = i
    end

    # Wait briefly for debounce timer (250 ms)
    Process.sleep(450)

    assert Repo.aggregate(from(u in DocumentYDocUpdate, where: u.document_id == ^doc.id), :count) == 0
    draft = Repo.get_by!(DocumentDraft, document_id: doc.id)
    assert is_binary(draft.ydoc_state)
    assert String.length(read_body(doc.id)) == 50
  end

  test "persists and presents dual-anchor fields on annotations", %{author: author, doc: doc} do
    assert {:ok, ann} =
             Annotations.create(author, doc, %{
               "node_id" => "ambient-mode",
               "kind" => "comment",
               "anchor_quote" => "sidecarless mesh",
               "rel_start" => "AQIDBA==",
               "rel_end" => "BQYHCA==",
               "prefix" => "moves to a ",
               "suffix" => " architecture",
               "body" => "Clarify mTLS identity guarantees here."
             })

    assert ann.rel_start == "AQIDBA=="
    assert ann.rel_end == "BQYHCA=="
    assert ann.prefix == "moves to a "
    assert ann.suffix == " architecture"

    presented = Presenters.annotation(ann)
    assert presented.rel_start == "AQIDBA=="
    assert presented.rel_end == "BQYHCA=="
    assert presented.prefix == "moves to a "
    assert presented.suffix == " architecture"
  end

  test "applies agent edits directly to Y.Doc XML fragment & meta and persists deltas", %{author: author, doc: doc} do
    assert {:ok, %{action: "set_meta", field: "title"}} =
             YDoc.apply_agent_edit(doc.id, %{"action" => "set_meta", "field" => "title", "value" => "Agent Title"}, author)

    assert {:ok, %{action: "insert_paragraph", node_id: "p-live-1"}} =
             YDoc.apply_agent_edit(
               doc.id,
               %{"action" => "insert_paragraph", "node_id" => "p-live-1", "text" => "Initial agent paragraph"},
               author
             )

    assert {:ok, %{action: "replace_node_text", node_id: "p-live-1"}} =
             YDoc.apply_agent_edit(
               doc.id,
               %{"action" => "replace_node_text", "node_id" => "p-live-1", "text" => "Updated by agent"},
               author
             )

    assert {:error, :node_not_found} =
             YDoc.apply_agent_edit(
               doc.id,
               %{"action" => "replace_node_text", "node_id" => "does-not-exist", "text" => "nope"},
               author
             )

    stop_room(doc.id)

    {:ok, replayed} = YDoc.get_doc(doc.id)
    assert replayed |> Yex.Doc.get_map("meta") |> Yex.Map.get("title") == "Agent Title"
    xml_str = replayed |> Yex.Doc.get_xml_fragment("content") |> Yex.XmlFragment.to_string()
    assert xml_str =~ "Updated by agent"
    assert xml_str =~ "p-live-1"
  end
end
