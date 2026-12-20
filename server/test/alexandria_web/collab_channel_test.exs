defmodule AlexandriaWeb.CollabChannelTest do
  use AlexandriaWeb.ConnCase, async: false
  import Phoenix.ChannelTest, except: [connect: 2, connect: 3, push: 3]

  @moduletag :db
  @endpoint AlexandriaWeb.Endpoint

  alias Alexandria.{Accounts, Documents, Publishing, YDoc}
  alias AlexandriaWeb.{CollabChannel, CollabSocket}

  @example_path Path.expand("../../../spec/examples/istio-migration.xml", __DIR__)

  setup do
    old_renderer = Application.get_env(:alexandria, :renderer_adapter)
    Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)

    tmp_dir = Path.join(System.tmp_dir!(), "alex_chan_test_#{System.unique_integer([:positive])}")
    old_storage = Application.get_env(:alexandria, :storage_dir)
    Application.put_env(:alexandria, :storage_dir, tmp_dir)

    {:ok, author} = Accounts.register_user(%{email: "ch_author@example.com", password: "password123"})
    {:ok, editor} = Accounts.register_user(%{email: "ch_editor@example.com", password: "password123"})
    {:ok, commenter} = Accounts.register_user(%{email: "ch_commenter@example.com", password: "password123"})
    {:ok, viewer} = Accounts.register_user(%{email: "ch_viewer@example.com", password: "password123"})

    xml = File.read!(@example_path)
    {:ok, %{document: shared_doc}} = Publishing.publish_new(author, %{"xml" => xml, "visibility" => "shared"})
    {:ok, %{document: private_doc}} = Publishing.publish_new(author, %{"xml" => xml, "visibility" => "private"})

    {:ok, _} = Documents.upsert_collaborator(author, shared_doc, %{"email" => editor.email, "role" => "editor"})
    {:ok, _} = Documents.upsert_collaborator(author, shared_doc, %{"email" => commenter.email, "role" => "commenter"})
    {:ok, _} = Documents.upsert_collaborator(author, shared_doc, %{"email" => viewer.email, "role" => "viewer"})

    on_exit(fn ->
      for id <- [shared_doc.id, private_doc.id] do
        case Registry.lookup(Alexandria.YDocRegistry, id) do
          [{pid, _}] -> DynamicSupervisor.terminate_child(Alexandria.YDocSupervisor, pid)
          [] -> :ok
        end
      end

      File.rm_rf!(tmp_dir)
      if old_renderer, do: Application.put_env(:alexandria, :renderer_adapter, old_renderer)
      if old_storage, do: Application.put_env(:alexandria, :storage_dir, old_storage)
    end)

    {:ok,
     author: author,
     editor: editor,
     commenter: commenter,
     viewer: viewer,
     shared_doc: shared_doc,
     private_doc: private_doc,
     xml: xml}
  end

  defp connect_user(user) do
    {:ok, _tok, plaintext} = Accounts.create_api_token(user, "test-chan")
    Phoenix.ChannelTest.connect(CollabSocket, %{"token" => plaintext})
  end

  defp encode_sync_step1(ydoc) do
    sv = Yex.encode_state_vector!(ydoc)
    Yex.Sync.message_encode!({:sync, {:sync_step1, sv}})
  end

  defp encode_text_update(text, base_doc \\ nil) do
    doc = base_doc || Yex.Doc.new()
    before_sv = Yex.encode_state_vector!(doc)
    t = Yex.Doc.get_text(doc, "body")
    Yex.Text.insert(t, Yex.Text.length(t), text)
    update = Yex.encode_state_as_update!(doc, before_sv)
    {update, Yex.Sync.message_encode!({:sync, {:sync_update, update}})}
  end

  defp encode_awareness(client_id, name) do
    doc = Yex.Doc.with_options(%Yex.Doc.Options{client_id: client_id})
    {:ok, aw} = Yex.Awareness.new(doc)
    :ok = Yex.Awareness.set_local_state(aw, %{"user" => %{"name" => name}})
    {:ok, bin} = Yex.Awareness.encode_update(aw, [client_id])
    Yex.Sync.message_encode!({:awareness, bin})
  end

  test "socket auth accepts bearer token, session cookie, anonymous; rejects invalid bearer", %{author: author} do
    assert {:ok, s1} = connect_user(author)
    assert s1.assigns.current_user.id == author.id

    assert :error = Phoenix.ChannelTest.connect(CollabSocket, %{"token" => "alex_invalid_token"})

    session_tok = Accounts.create_session_token(author)
    assert {:ok, s2} = Phoenix.ChannelTest.connect(CollabSocket, %{}, connect_info: %{session: %{"session_token" => session_tok}})
    assert s2.assigns.current_user.id == author.id
    assert s2.assigns.auth_method == :session

    assert {:ok, s3} = Phoenix.ChannelTest.connect(CollabSocket, %{})
    assert s3.assigns.current_user == nil
    assert s3.assigns.auth_method == :anonymous
  end

  test "enforces join RBAC for private vs shared documents", %{shared_doc: shared_doc, private_doc: private_doc, viewer: viewer, author: author} do
    {:ok, anon_sock} = Phoenix.ChannelTest.connect(CollabSocket, %{})
    assert {:ok, reply, _} = subscribe_and_join(anon_sock, CollabChannel, "doc:#{shared_doc.id}:collab")
    assert reply.role == "viewer"
    assert reply.can_edit == false
    assert reply.can_comment == false

    assert {:error, %{reason: "forbidden"}} =
             subscribe_and_join(anon_sock, CollabChannel, "doc:#{private_doc.id}:collab")

    {:ok, viewer_sock} = connect_user(viewer)
    assert {:error, %{reason: "forbidden"}} =
             subscribe_and_join(viewer_sock, CollabChannel, "doc:#{private_doc.id}:collab")

    {:ok, author_sock} = connect_user(author)
    assert {:ok, reply, _} = subscribe_and_join(author_sock, CollabChannel, "doc:#{private_doc.id}:collab")
    assert reply.role == "author"
    assert reply.can_edit == true
  end

  test "syncs updates between editor and viewer, rejects writes from commenter/viewer/anon", %{
    shared_doc: doc,
    editor: editor,
    commenter: commenter,
    viewer: viewer
  } do
    topic = "doc:#{doc.id}:collab"

    {:ok, editor_sock} = connect_user(editor)
    {:ok, _, editor_ch} = subscribe_and_join(editor_sock, CollabChannel, topic)

    {:ok, commenter_sock} = connect_user(commenter)
    {:ok, _, commenter_ch} = subscribe_and_join(commenter_sock, CollabChannel, topic)

    {:ok, viewer_sock} = connect_user(viewer)
    {:ok, _, viewer_ch} = subscribe_and_join(viewer_sock, CollabChannel, topic)

    {:ok, anon_sock} = Phoenix.ChannelTest.connect(CollabSocket, %{})
    {:ok, _, anon_ch} = subscribe_and_join(anon_sock, CollabChannel, topic)

    # Editor performs initial yjs_sync handshake -> receives sync_step2 + server sync_step1
    step1 = encode_sync_step1(Yex.Doc.new())
    Phoenix.ChannelTest.push(editor_ch, "yjs_sync", {:binary, step1})
    assert_push "yjs", {:binary, step2_frame}
    assert {:ok, {:sync, {:sync_step2, _}}} = Yex.Sync.message_decode(step2_frame)
    assert_push "yjs", {:binary, server_step1}
    assert {:ok, {:sync, {:sync_step1, _}}} = Yex.Sync.message_decode(server_step1)

    # Editor pushes a Yjs document update -> persisted & broadcast to peers
    {_raw_update, update_frame} = encode_text_update("Live collaborative edit")
    Phoenix.ChannelTest.push(editor_ch, "yjs", {:binary, update_frame})

    assert_push "yjs", {:binary, ^update_frame}

    {:ok, server_doc} = YDoc.get_doc(doc.id)
    assert server_doc |> Yex.Doc.get_text("body") |> Yex.Text.to_string() == "Live collaborative edit"

    # Commenter, viewer, and anon MUST be rejected when pushing sync_update or sync_step2
    {bad_raw, bad_update_frame} = encode_text_update("Unauthorized")
    ref = Phoenix.ChannelTest.push(commenter_ch, "yjs", {:binary, bad_update_frame})
    assert_reply ref, :error, %{reason: "forbidden"}

    ref2 = Phoenix.ChannelTest.push(viewer_ch, "yjs", {:binary, bad_update_frame})
    assert_reply ref2, :error, %{reason: "forbidden"}

    ref3 = Phoenix.ChannelTest.push(anon_ch, "yjs", {:binary, bad_update_frame})
    assert_reply ref3, :error, %{reason: "forbidden"}

    bad_step2_frame = Yex.Sync.message_encode!({:sync, {:sync_step2, bad_raw}})
    ref4 = Phoenix.ChannelTest.push(commenter_ch, "yjs", {:binary, bad_step2_frame})
    assert_reply ref4, :error, %{reason: "forbidden"}

    # Awareness: commenter IS allowed; viewer and anon are REJECTED
    commenter_aw = encode_awareness(10_001, "Commenter Pat")
    Phoenix.ChannelTest.push(commenter_ch, "yjs", {:binary, commenter_aw})
    assert_push "yjs", {:binary, ^commenter_aw}

    viewer_aw = encode_awareness(10_002, "Viewer Val")
    ref_v_aw = Phoenix.ChannelTest.push(viewer_ch, "yjs", {:binary, viewer_aw})
    assert_reply ref_v_aw, :error, %{reason: "forbidden"}

    anon_aw = encode_awareness(10_003, "Anon")
    ref_a_aw = Phoenix.ChannelTest.push(anon_ch, "yjs", {:binary, anon_aw})
    assert_reply ref_a_aw, :error, %{reason: "forbidden"}

    # Server doc was never mutated by rejected writes
    {:ok, server_doc_after} = YDoc.get_doc(doc.id)
    assert server_doc_after |> Yex.Doc.get_text("body") |> Yex.Text.to_string() == "Live collaborative edit"

    # Oversized frame rejected
    huge = :binary.copy(<<0>>, YDoc.max_frame_bytes() + 1)
    ref_huge = Phoenix.ChannelTest.push(editor_ch, "yjs", {:binary, huge})
    assert_reply ref_huge, :error, %{reason: "payload_too_large"}

    # Non-binary / malformed frames rejected
    ref_bad = Phoenix.ChannelTest.push(editor_ch, "yjs", %{"not" => "binary"})
    assert_reply ref_bad, :error, %{reason: "invalid_message"}
  end

  test "POST /api/v1/documents/:id/draft/publish_xml validates, authorizes, and publishes v2", %{
    conn: conn,
    author: author,
    editor: editor,
    viewer: viewer,
    shared_doc: doc,
    xml: xml
  } do
    updated_xml = String.replace(xml, "<title>Istio Migration Proposal</title>", "<title>Published via TipTap XML</title>")
    {:ok, _tok, editor_token} = Accounts.create_api_token(editor, "pub-xml")
    {:ok, _tok, viewer_token} = Accounts.create_api_token(viewer, "pub-xml-v")

    # Unauthenticated -> 401
    unauth = post(conn, ~p"/api/v1/documents/#{doc.id}/draft/publish_xml", %{"xml" => updated_xml})
    assert json_response(unauth, 401)

    # Viewer bearer -> 403
    forb =
      conn
      |> put_req_header("authorization", "Bearer #{viewer_token}")
      |> post(~p"/api/v1/documents/#{doc.id}/draft/publish_xml", %{"xml" => updated_xml})

    assert json_response(forb, 403)

    # Invalid XML -> 422
    bad =
      conn
      |> put_req_header("authorization", "Bearer #{editor_token}")
      |> post(~p"/api/v1/documents/#{doc.id}/draft/publish_xml", %{"xml" => "<document><broken"})

    assert json_response(bad, 422)["error"] == "validation_failed"

    # Valid bearer publish -> 201 v2
    ok =
      conn
      |> put_req_header("authorization", "Bearer #{editor_token}")
      |> post(~p"/api/v1/documents/#{doc.id}/draft/publish_xml", %{
        "xml" => updated_xml,
        "provenance" => %{"notes" => "TipTap v3 publish test"}
      })

    body = json_response(ok, 201)
    assert body["version"]["version"] == 2
    assert body["version"]["title"] == "Published via TipTap XML"
    assert body["document"]["my_role"] == "editor"

    # Browser session cookie + CSRF token -> 201 v3
    v3_xml = String.replace(updated_xml, "Published via TipTap XML", "Published via Session CSRF")
    session_token = Accounts.create_session_token(author)
    csrf_token = Plug.CSRFProtection.get_csrf_token()

    ok_session =
      conn
      |> init_test_session(%{"session_token" => session_token})
      |> put_req_header("x-csrf-token", csrf_token)
      |> post(~p"/api/v1/documents/#{doc.id}/draft/publish_xml", %{"xml" => v3_xml})

    body_v3 = json_response(ok_session, 201)
    assert body_v3["version"]["version"] == 3
    assert body_v3["version"]["title"] == "Published via Session CSRF"
    assert body_v3["document"]["my_role"] == "author"
  end
end
