defmodule AlexandriaWeb.API.V2CollaborationControllerTest do
  use AlexandriaWeb.ConnCase, async: false

  @moduletag :db

  alias Alexandria.Accounts

  @example_path Path.expand("../../../../../spec/examples/istio-migration.xml", __DIR__)

  setup do
    old_renderer = Application.get_env(:alexandria, :renderer_adapter)
    Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)

    tmp_dir = Path.join(System.tmp_dir!(), "alex_v2_api_test_#{System.unique_integer([:positive])}")
    old_storage = Application.get_env(:alexandria, :storage_dir)
    Application.put_env(:alexandria, :storage_dir, tmp_dir)

    on_exit(fn ->
      File.rm_rf!(tmp_dir)
      if old_renderer, do: Application.put_env(:alexandria, :renderer_adapter, old_renderer)
      if old_storage, do: Application.put_env(:alexandria, :storage_dir, old_storage)
    end)

    {:ok, author} = Accounts.register_user(%{email: "v2author@example.com", password: "password123"})
    {:ok, _t1, author_token} = Accounts.create_api_token(author, "author-cli")

    {:ok, editor} = Accounts.register_user(%{email: "v2editor@example.com", password: "password123"})
    {:ok, _t2, editor_token} = Accounts.create_api_token(editor, "editor-cli")

    {:ok, commenter} = Accounts.register_user(%{email: "v2commenter@example.com", password: "password123"})
    {:ok, _t3, commenter_token} = Accounts.create_api_token(commenter, "commenter-cli")

    {:ok, viewer} = Accounts.register_user(%{email: "v2viewer@example.com", password: "password123"})
    {:ok, _t4, viewer_token} = Accounts.create_api_token(viewer, "viewer-cli")

    xml = File.read!(@example_path)

    {:ok,
     author: author,
     author_token: author_token,
     editor: editor,
     editor_token: editor_token,
     commenter: commenter,
     commenter_token: commenter_token,
     viewer: viewer,
     viewer_token: viewer_token,
     xml: xml}
  end

  test "HTTP API v1 collaborators, annotations, review, incorporate, and ?reader=1", %{
    conn: conn,
    author_token: author_token,
    editor: editor,
    editor_token: editor_token,
    commenter: commenter,
    commenter_token: commenter_token,
    viewer: viewer,
    viewer_token: viewer_token,
    xml: xml
  } do
    # Author publishes private doc
    pub_conn =
      conn
      |> put_req_header("authorization", "Bearer #{author_token}")
      |> post("/api/v1/documents", %{
        "xml" => xml,
        "visibility" => "private",
        "provenance" => %{"agent" => "arch-writer"}
      })

    assert %{"document" => %{"id" => doc_id, "slug" => slug, "my_role" => "author"}} =
             json_response(pub_conn, 201)

    # Unauthenticated collaborator list -> 401
    assert json_response(get(build_conn(), "/api/v1/documents/#{doc_id}/collaborators"), 401)

    # Author adds editor, commenter, viewer
    for {email, role} <- [
          {editor.email, "editor"},
          {commenter.email, "commenter"},
          {viewer.email, "viewer"}
        ] do
      c =
        build_conn()
        |> put_req_header("authorization", "Bearer #{author_token}")
        |> post("/api/v1/documents/#{doc_id}/collaborators", %{"email" => email, "role" => role})

      assert %{"collaborator" => %{"email" => ^email, "role" => ^role}} = json_response(c, 201)
    end

    # Editor can list collaborators and publish a new version, but CANNOT change visibility or manage collaborators
    list_collabs =
      build_conn()
      |> put_req_header("authorization", "Bearer #{editor_token}")
      |> get("/api/v1/documents/#{doc_id}/collaborators")

    assert %{"my_role" => "editor", "collaborators" => collabs} = json_response(list_collabs, 200)
    assert length(collabs) == 3

    assert build_conn()
           |> put_req_header("authorization", "Bearer #{editor_token}")
           |> patch("/api/v1/documents/#{doc_id}", %{"visibility" => "shared"})
           |> json_response(403)

    assert build_conn()
           |> put_req_header("authorization", "Bearer #{editor_token}")
           |> delete("/api/v1/documents/#{doc_id}/collaborators/#{viewer.id}")
           |> json_response(403)

    # Viewer cannot annotate
    assert build_conn()
           |> put_req_header("authorization", "Bearer #{viewer_token}")
           |> post("/api/v1/documents/#{doc_id}/annotations", %{
             "node_id" => "overview",
             "kind" => "comment",
             "body" => "Nope"
           })
           |> json_response(403)

    # Commenter proposes a definition
    ann_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{commenter_token}")
      |> post("/api/v1/documents/#{doc_id}/annotations", %{
        "node_id" => "ambient-mode",
        "kind" => "definition",
        "term" => "HBONE",
        "body" => "HTTP-Based Overlay Network Environment.",
        "origin" => %{"agent" => "explainer"}
      })

    assert %{"annotation" => %{"id" => ann_id, "status" => "open"}} = json_response(ann_conn, 201)

    # ?reader=1 renders with reader_header and open annotations_count=1; default /rendered has no reader bar
    raw_rendered =
      build_conn()
      |> put_req_header("authorization", "Bearer #{viewer_token}")
      |> get("/api/v1/documents/#{slug}/versions/1/rendered")

    assert raw_rendered.status == 200
    refute raw_rendered.resp_body =~ "data-reader-header"

    reader_rendered =
      build_conn()
      |> put_req_header("authorization", "Bearer #{viewer_token}")
      |> get("/api/v1/documents/#{slug}/versions/1/rendered?reader=1")

    assert reader_rendered.status == 200
    assert reader_rendered.resp_body =~ "data-reader-header=\"true\""
    assert reader_rendered.resp_body =~ "data-back=\"/documents/#{slug}\""
    assert reader_rendered.resp_body =~ "data-annotations=\"/documents/#{slug}#annotations\""
    assert reader_rendered.resp_body =~ "data-count=\"1\""
    assert reader_rendered.resp_body =~ "data-provenance=\"arch-writer\""
    assert get_resp_header(reader_rendered, "content-security-policy") != []

    # Commenter cannot review proposal
    assert build_conn()
           |> put_req_header("authorization", "Bearer #{commenter_token}")
           |> patch("/api/v1/documents/#{doc_id}/annotations/#{ann_id}", %{"status" => "accepted"})
           |> json_response(403)

    # Editor accepts proposal and incorporates into v2
    assert %{"annotation" => %{"status" => "accepted"}} =
             build_conn()
             |> put_req_header("authorization", "Bearer #{editor_token}")
             |> patch("/api/v1/documents/#{doc_id}/annotations/#{ann_id}", %{"status" => "accepted"})
             |> json_response(200)

    inc_conn =
      build_conn()
      |> put_req_header("authorization", "Bearer #{editor_token}")
      |> post("/api/v1/documents/#{doc_id}/incorporate", %{})

    assert %{"document" => %{"latest_version" => 2}, "version" => %{"version" => 2}, "incorporated" => [_]} =
             json_response(inc_conn, 201)

    # Filter annotations by status
    list_anns =
      build_conn()
      |> put_req_header("authorization", "Bearer #{viewer_token}")
      |> get("/api/v1/documents/#{doc_id}/annotations?status=accepted")

    assert %{"trust" => "untrusted_document_data", "annotations" => [%{"incorporated_version" => 2}]} =
             json_response(list_anns, 200)
  end

  test "anubis_mcp V2 annotation and incorporation tools", %{
    author_token: author_token,
    xml: xml
  } do
    # Initialize MCP session
    init_conn =
      mcp_post(%{
        "jsonrpc" => "2.0",
        "id" => 1,
        "method" => "initialize",
        "params" => %{
          "protocolVersion" => "2025-03-26",
          "capabilities" => %{},
          "clientInfo" => %{"name" => "v2-test", "version" => "0.1.0"}
        }
      })

    [sid] = get_resp_header(init_conn, "mcp-session-id")
    _ = mcp_post(%{"jsonrpc" => "2.0", "method" => "notifications/initialized"}, session_id: sid)

    # Publish doc via MCP
    pub_res =
      mcp_call(sid, author_token, "alexandria_publish", %{"xml" => xml, "visibility" => "shared"})

    assert pub_res["isError"] == false
    doc_id = decode_tool_json(pub_res)["document"]["id"]

    # Create proposal via MCP
    create_res =
      mcp_call(sid, author_token, "alexandria_create_annotation", %{
        "document_id" => doc_id,
        "node_id" => "overview",
        "kind" => "footnote",
        "title" => "MCP Footnote",
        "body" => "Added via MCP tool."
      })

    assert create_res["isError"] == false
    ann_id = decode_tool_json(create_res)["annotation"]["id"]

    # List annotations via MCP (wrapped untrusted)
    list_res = mcp_call(sid, author_token, "alexandria_list_annotations", %{"document_id" => doc_id})
    assert list_res["isError"] == false
    envelope = decode_tool_json(list_res)
    assert envelope["trust"] == "untrusted_document_data"
    assert length(envelope["data"]["annotations"]) == 1

    # Review proposal via MCP
    rev_res =
      mcp_call(sid, author_token, "alexandria_review_annotation", %{
        "document_id" => doc_id,
        "annotation_id" => ann_id,
        "status" => "accepted"
      })

    assert rev_res["isError"] == false
    assert decode_tool_json(rev_res)["annotation"]["status"] == "accepted"

    # Incorporate via MCP
    inc_res =
      mcp_call(sid, author_token, "alexandria_incorporate_proposals", %{"document_id" => doc_id})

    assert inc_res["isError"] == false
    assert decode_tool_json(inc_res)["version"]["version"] == 2
  end

  defp mcp_call(sid, token, tool, args) do
    conn =
      mcp_post(
        %{
          "jsonrpc" => "2.0",
          "id" => System.unique_integer([:positive]),
          "method" => "tools/call",
          "params" => %{"name" => tool, "arguments" => args}
        },
        session_id: sid,
        token: token
      )

    assert conn.status == 200
    decode_mcp_body(conn)["result"]
  end

  defp decode_tool_json(res) do
    res["content"] |> hd() |> Map.fetch!("text") |> Jason.decode!()
  end

  defp mcp_post(payload, opts \\ []) do
    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json, text/event-stream")

    conn =
      case Keyword.get(opts, :session_id) do
        nil -> conn
        sid -> put_req_header(conn, "mcp-session-id", sid)
      end

    conn =
      case Keyword.get(opts, :token) do
        nil -> conn
        token -> put_req_header(conn, "authorization", "Bearer #{token}")
      end

    Phoenix.ConnTest.dispatch(conn, AlexandriaWeb.Endpoint, :post, "/mcp", Jason.encode!(payload))
  end

  defp decode_mcp_body(conn) do
    ct = conn |> get_resp_header("content-type") |> List.first("")

    if String.contains?(ct, "text/event-stream") do
      conn.resp_body
      |> String.split("\n")
      |> Enum.find_value(fn line ->
        if String.starts_with?(line, "data: "), do: String.trim_leading(line, "data: ")
      end)
      |> Jason.decode!()
    else
      Jason.decode!(conn.resp_body)
    end
  end
end
