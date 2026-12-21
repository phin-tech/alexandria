defmodule Alexandria.MarkdownPublishingTest do
  use AlexandriaWeb.ConnCase, async: false

  @moduletag :db

  alias Alexandria.{Accounts, Annotations, Documents, Publishing, Sandbox}
  alias AlexandriaWeb.SandboxPlug

  setup do
    tmp_dir = Path.join(System.tmp_dir!(), "alex_md_test_#{System.unique_integer([:positive])}")
    old_storage = Application.get_env(:alexandria, :storage_dir)
    old_renderer = Application.get_env(:alexandria, :renderer_adapter)
    Application.put_env(:alexandria, :storage_dir, tmp_dir)
    Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)

    on_exit(fn ->
      File.rm_rf!(tmp_dir)
      if old_storage, do: Application.put_env(:alexandria, :storage_dir, old_storage)
      if old_renderer, do: Application.put_env(:alexandria, :renderer_adapter, old_renderer)
    end)

    {:ok, owner} = Accounts.register_user(%{email: "md_owner@example.com", password: "password123"})
    {:ok, _tok, owner_token} = Accounts.create_api_token(owner, "md-cli")
    {:ok, other} = Accounts.register_user(%{email: "md_other@example.com", password: "password123"})

    md = """
    ---
    tags: [rfc, markdown]
    status: draft
    ---

    # API Rollout Plan

    We are migrating ~~v0~~ **v1** endpoints.

    > [!NOTE]
    > Shadow traffic runs for 48 hours.
    """

    {:ok, owner: owner, owner_token: owner_token, other: other, md: md}
  end

  test "publishes versioned GFM documents via HTTP API, serves markdown source, and enforces RBAC", %{
    conn: conn,
    owner: owner,
    owner_token: owner_token,
    other: other,
    md: md
  } do
    # Validate endpoint supports markdown
    val_resp =
      conn
      |> post("/api/v1/validate", %{"markdown" => md})
      |> json_response(200)

    assert val_resp["valid"] == true
    assert val_resp["format"] == "markdown"
    assert val_resp["title"] == "API Rollout Plan"

    # Publish v1
    resp =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> post("/api/v1/documents", %{
        "kind" => "markdown",
        "markdown" => md,
        "slug" => "api-rollout-plan",
        "visibility" => "private",
        "provenance" => %{"agent" => "md-bot"}
      })
      |> json_response(201)

    assert resp["document"]["kind"] == "markdown"
    assert resp["document"]["title"] == "API Rollout Plan"
    assert resp["document"]["tags"] == ["rfc", "markdown"]
    assert resp["document"]["status"] == "draft"
    assert resp["manifest"]["format"] == "markdown"

    doc = Documents.get_document("api-rollout-plan")
    v1 = Documents.get_version(doc, 1)
    assert is_nil(v1.xml_key)
    assert is_binary(v1.markdown_key)

    # RBAC enforced on private markdown docs
    refute Documents.can_read?(other, doc)
    assert conn |> get("/api/v1/documents/api-rollout-plan/versions/1/source") |> response(403)

    # /source serves raw text/markdown
    src_conn =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> get("/api/v1/documents/api-rollout-plan/versions/1/source")

    assert src_conn.status == 200
    assert [ct] = get_resp_header(src_conn, "content-type")
    assert ct =~ "text/markdown"
    assert src_conn.resp_body == md

    # /documents/:id/md serves exact original markdown (and enforces RBAC)
    assert conn |> get("/documents/api-rollout-plan/md") |> response(403)

    md_conn =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> get("/documents/api-rollout-plan/md")

    assert md_conn.status == 200
    assert [md_ct] = get_resp_header(md_conn, "content-type")
    assert md_ct =~ "text/markdown"
    assert md_conn.resp_body == md

    # SandboxPlug refuses markdown documents (only html reports belong there)
    token = Sandbox.sign_version_token(doc.id, 1)
    sb_conn = Plug.Test.conn(:get, "/sandbox/reports/#{token}") |> SandboxPlug.call([])
    assert sb_conn.status == 403

    # Publish v2 via Publishing.publish_version
    v2_md = String.replace(md, "48 hours", "72 hours")
    assert {:ok, %{document: doc2, version: v2}} = Publishing.publish_version(owner, doc, %{"markdown" => v2_md})
    assert doc2.latest_version == 2
    assert v2.version == 2

    # /documents/:id/v/1/md serves v1, /documents/:id/md serves v2
    v1_md_conn =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> get("/documents/api-rollout-plan/v/1/md")

    assert v1_md_conn.status == 200
    assert v1_md_conn.resp_body =~ "48 hours"

    v2_md_conn =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> get("/api/v1/documents/api-rollout-plan/md")

    assert v2_md_conn.status == 200
    assert v2_md_conn.resp_body =~ "72 hours"

    # Annotations work on markdown documents, incorporate_proposals returns unsupported_kind
    assert {:ok, _ann} =
             Annotations.create(owner, doc2, %{
               "node_id" => "overview",
               "kind" => "comment",
               "body" => "Looks solid."
             })

    assert {:error, :unsupported_kind} = Publishing.incorporate_proposals(owner, doc2)
  end

  test "serves /md for XML documents via AST exporter and rejects HTML reports with 406", %{
    conn: conn,
    owner: owner
  } do
    xml = File.read!(Path.expand("../../../spec/examples/what-is-alexandria.xml", __DIR__))
    assert {:ok, %{document: xml_doc}} = Publishing.publish_new(owner, %{"xml" => xml, "visibility" => "shared", "slug" => "what-is-alexandria"})

    md_conn = conn |> get("/documents/what-is-alexandria/md")
    assert md_conn.status == 200
    assert [ct] = get_resp_header(md_conn, "content-type")
    assert ct =~ "text/markdown"
    assert md_conn.resp_body =~ "# What is Alexandria?"
    assert md_conn.resp_body =~ "```mermaid"

    assert {:ok, %{document: html_doc}} =
             Publishing.publish_new_html(owner, %{"html" => "<html><title>Rpt</title><body>hi</body></html>", "visibility" => "shared"})

    html_md_conn = conn |> get("/documents/#{Documents.public_id(html_doc)}/md")
    assert html_md_conn.status == 406
    assert xml_doc.kind == "xml"
  end
end
