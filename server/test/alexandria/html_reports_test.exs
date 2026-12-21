defmodule Alexandria.HtmlReportsTest do
  use AlexandriaWeb.ConnCase, async: false

  @moduletag :db

  alias Alexandria.{Accounts, Annotations, Documents, Publishing, Sandbox}
  alias AlexandriaWeb.SandboxPlug

  setup do
    tmp_dir = Path.join(System.tmp_dir!(), "alex_html_test_#{System.unique_integer([:positive])}")
    old_storage = Application.get_env(:alexandria, :storage_dir)
    Application.put_env(:alexandria, :storage_dir, tmp_dir)

    on_exit(fn ->
      File.rm_rf!(tmp_dir)
      if old_storage, do: Application.put_env(:alexandria, :storage_dir, old_storage)
    end)

    {:ok, owner} = Accounts.register_user(%{email: "ds_owner@example.com", password: "password123"})
    {:ok, _tok, owner_token} = Accounts.create_api_token(owner, "ds-cli")
    {:ok, commenter} = Accounts.register_user(%{email: "ds_reviewer@example.com", password: "password123"})
    {:ok, other} = Accounts.register_user(%{email: "ds_other@example.com", password: "password123"})

    html = """
    <!DOCTYPE html>
    <html lang="en">
      <head><meta charset="utf-8"><title>Q4 Churn &amp; Retention Analysis</title></head>
      <body><h1>Interactive Report</h1><script>window.__ran = true;</script></body>
    </html>
    """

    {:ok, owner: owner, owner_token: owner_token, commenter: commenter, other: other, html: html}
  end

  test "publishes versioned HTML reports, extracts title, enforces RBAC, and isolates execution", %{
    conn: conn,
    owner: owner,
    owner_token: owner_token,
    commenter: commenter,
    other: other,
    html: html
  } do
    # Validation guards
    assert {:error, [%{code: "empty_html"}]} = Publishing.publish_new_html(owner, %{"html" => ""})
    assert {:error, [%{code: "invalid_html"}]} = Publishing.publish_new_html(owner, %{"html" => "hi\0bye"})

    # Publish via HTTP API (multipart/JSON)
    resp =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> post("/api/v1/documents", %{
        "kind" => "html",
        "html" => html,
        "slug" => "q4-churn-report",
        "visibility" => "private",
        "tags" => ["quarto", "data-science"],
        "provenance" => %{"agent" => "quarto-runner"}
      })
      |> json_response(201)

    assert resp["document"]["kind"] == "html"
    assert resp["document"]["title"] == "Q4 Churn & Retention Analysis"
    assert resp["document"]["tags"] == ["quarto", "data-science"]
    assert resp["manifest"]["format"] == "html"
    assert resp["manifest"]["interactive"] == true

    doc = Documents.get_document("q4-churn-report")
    v1 = Documents.get_version(doc, 1)
    assert is_nil(v1.xml_key)

    # Private RBAC enforced
    refute Documents.can_read?(other, doc)
    refute Documents.can_read?(nil, doc)
    assert conn |> get("/api/v1/documents/q4-churn-report/versions/1/rendered") |> response(403)

    # Main origin NEVER executes HTML inline: redirects to isolated sandbox origin
    redir_conn =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> get("/api/v1/documents/q4-churn-report/versions/1/rendered")

    assert redir_conn.status == 302
    [location] = get_resp_header(redir_conn, "location")
    assert String.starts_with?(location, Sandbox.sandbox_origin() <> "/sandbox/reports/")

    # ?download=1 and /source serve attachment with strict CSP + nosniff
    dl_conn =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> get("/api/v1/documents/q4-churn-report/versions/1/rendered?download=1")

    assert dl_conn.status == 200
    assert dl_conn.resp_body =~ "Interactive Report"
    refute dl_conn.resp_body =~ "data-alexandria-bridge"
    assert ["nosniff"] = get_resp_header(dl_conn, "x-content-type-options")
    assert [disp] = get_resp_header(dl_conn, "content-disposition")
    assert disp =~ "attachment;"
    assert ["default-src 'none'; frame-ancestors 'none'"] = get_resp_header(dl_conn, "content-security-policy")

    src_conn =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> get("/api/v1/documents/q4-churn-report/versions/1/source")

    assert src_conn.status == 200
    assert [src_disp] = get_resp_header(src_conn, "content-disposition")
    assert src_disp =~ "attachment;"

    # SandboxPlug serves valid signed token with strict isolated CSP
    token = location |> String.split("/") |> List.last()
    sb_conn = Plug.Test.conn(:get, "/sandbox/reports/#{token}") |> SandboxPlug.call([])
    assert sb_conn.status == 200
    assert sb_conn.resp_body =~ "window.__ran = true"
    assert sb_conn.resp_body =~ "data-alexandria-bridge"
    [sb_csp] = get_resp_header(sb_conn, "content-security-policy")
    assert sb_csp =~ "connect-src data: blob:"
    assert sb_csp =~ "form-action 'none'"
    assert sb_csp =~ "frame-ancestors"
    assert ["nosniff"] = get_resp_header(sb_conn, "x-content-type-options")
    assert ["private, no-store"] = get_resp_header(sb_conn, "cache-control")

    # Tampered token rejected
    bad_conn = Plug.Test.conn(:get, "/sandbox/reports/tampered-token") |> SandboxPlug.call([])
    assert bad_conn.status == 403

    # Publish v2
    v2_html = String.replace(html, "Interactive Report", "Interactive Report v2")
    assert {:ok, %{document: doc2, version: v2}} = Publishing.publish_version(owner, doc, %{"html" => v2_html})
    assert doc2.latest_version == 2
    assert v2.version == 2

    # Document-level comments work for collaborators
    {:ok, _} = Documents.upsert_collaborator(owner, doc2, %{"email" => commenter.email, "role" => "commenter"})
    assert {:ok, comment} =
             Annotations.create(commenter, doc2, %{
               "node_id" => "document",
               "kind" => "comment",
               "body" => "Churn spike in cohort B looks interesting."
             })

    assert {:ok, reply} =
             Annotations.create(owner, doc2, %{
               "parent_id" => comment.id,
               "node_id" => "document",
               "kind" => "comment",
               "body" => "Good catch — caused by pricing test."
             })

    assert reply.parent_id == comment.id

    # Deleting the document immediately revokes sandbox token access
    assert {:ok, _} = Documents.delete_document(owner, doc2)
    deleted_conn = Plug.Test.conn(:get, "/sandbox/reports/#{token}") |> SandboxPlug.call([])
    assert deleted_conn.status == 404
  end

  test "SandboxPlug refuses to serve semantic XML documents", %{owner: owner} do
    xml = File.read!(Path.expand("../../../spec/examples/istio-migration.xml", __DIR__))
    old_renderer = Application.get_env(:alexandria, :renderer_adapter)
    Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)
    on_exit(fn -> if old_renderer, do: Application.put_env(:alexandria, :renderer_adapter, old_renderer) end)

    assert {:ok, %{document: xml_doc}} = Publishing.publish_new(owner, %{"xml" => xml, "visibility" => "shared"})
    token = Sandbox.sign_version_token(xml_doc.id, 1)
    conn = Plug.Test.conn(:get, "/sandbox/reports/#{token}") |> SandboxPlug.call([])
    assert conn.status == 403
  end
end
