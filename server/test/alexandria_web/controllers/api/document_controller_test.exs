defmodule AlexandriaWeb.API.DocumentControllerTest do
  use AlexandriaWeb.ConnCase, async: false

  @moduletag :db

  alias Alexandria.Accounts

  @example_path Path.expand("../../../../../spec/examples/istio-migration.xml", __DIR__)

  setup do
    old_renderer = Application.get_env(:alexandria, :renderer_adapter)
    Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)

    tmp_dir = Path.join(System.tmp_dir!(), "alex_api_test_#{System.unique_integer([:positive])}")
    old_storage = Application.get_env(:alexandria, :storage_dir)
    Application.put_env(:alexandria, :storage_dir, tmp_dir)

    on_exit(fn ->
      File.rm_rf!(tmp_dir)
      if old_renderer, do: Application.put_env(:alexandria, :renderer_adapter, old_renderer)
      if old_storage, do: Application.put_env(:alexandria, :storage_dir, old_storage)
    end)

    {:ok, owner} = Accounts.register_user(%{email: "api_owner@example.com", password: "password123"})
    {:ok, owner_tok, owner_plaintext} = Accounts.create_api_token(owner, "owner-cli")
    {:ok, other} = Accounts.register_user(%{email: "api_other@example.com", password: "password123"})
    {:ok, _other_tok, other_plaintext} = Accounts.create_api_token(other, "other-cli")

    {:ok,
     owner_token: owner_plaintext,
     owner_token_id: owner_tok.id,
     other_token: other_plaintext,
     xml: File.read!(@example_path)}
  end

  test "full API round-trip: validate, publish, versions, artifacts, authz, CSP", %{
    conn: conn,
    owner_token: owner_token,
    other_token: other_token,
    xml: xml
  } do
    # Health
    assert %{"status" => "ok"} = conn |> get("/api/v1/health") |> json_response(200)

    # Validate (JSON)
    val =
      conn
      |> post("/api/v1/validate", %{"xml" => xml})
      |> json_response(200)

    assert val["valid"] == true
    assert val["title"] == "Istio Migration Proposal"

    # Validate (raw XML)
    val_xml =
      conn
      |> put_req_header("content-type", "application/xml")
      |> post("/api/v1/validate", xml)
      |> json_response(200)

    assert val_xml["valid"] == true

    # Publish requires auth
    assert conn |> post("/api/v1/documents", %{"xml" => xml}) |> json_response(401)

    # Publish private document with owner token
    pub =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> post("/api/v1/documents", %{
        "xml" => xml,
        "visibility" => "private",
        "provenance" => %{"agent" => "test-agent"},
        "context" => [%{"label" => "Note", "kind" => "note", "content" => "Context data"}]
      })
      |> json_response(201)

    doc_id = pub["document"]["id"]
    assert pub["version"]["version"] == 1

    # Private document forbidden for anonymous and other user
    assert conn |> get("/api/v1/documents/#{doc_id}") |> json_response(403)
    assert conn |> get("/api/v1/documents/#{doc_id}/versions/1/source") |> json_response(403)

    assert conn
           |> put_req_header("authorization", "Bearer #{other_token}")
           |> get("/api/v1/documents/#{doc_id}/versions/1/manifest")
           |> json_response(403)

    # Owner can fetch rendered HTML with strict CSP header
    rendered_conn =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> get("/api/v1/documents/#{doc_id}/versions/1/rendered")

    assert rendered_conn.status == 200
    assert rendered_conn.resp_body =~ "Istio Migration Proposal"
    [csp] = get_resp_header(rendered_conn, "content-security-policy")
    assert csp =~ "default-src 'none'"
    assert ["nosniff"] = get_resp_header(rendered_conn, "x-content-type-options")

    # Owner can fetch source, manifest, ast
    src_conn =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> get("/api/v1/documents/#{doc_id}/versions/latest/source")

    assert src_conn.status == 200
    assert src_conn.resp_body =~ "<title>Istio Migration Proposal</title>"
    assert ["nosniff"] = get_resp_header(src_conn, "x-content-type-options")

    manifest_json =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> get("/api/v1/documents/#{doc_id}/versions/1/manifest")
      |> json_response(200)

    assert manifest_json["manifest_version"] == "1.0"
    assert manifest_json["provenance"] == %{"agent" => "test-agent"}

    ast_json =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> get("/api/v1/documents/#{doc_id}/versions/1/ast")
      |> json_response(200)

    assert ast_json["version"] == "1.0"
    assert ast_json["title"] == "Istio Migration Proposal"

    # Toggle visibility to shared
    patched =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> patch("/api/v1/documents/#{doc_id}", %{"visibility" => "shared"})
      |> json_response(200)

    assert patched["document"]["visibility"] == "shared"

    # Now anonymous user can read
    assert conn |> get("/api/v1/documents/#{doc_id}") |> json_response(200)
  end

  test "serves version-published SVG assets from /api/v1/documents/:id/assets/:name with strict CSP", %{
    conn: conn,
    owner_token: owner_token,
    xml: xml
  } do
    svg = ~s{<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 10 10"><rect width="10" height="10"/></svg>}
    svg_path = Path.join(System.tmp_dir!(), "flow_#{System.unique_integer([:positive])}.svg")
    File.write!(svg_path, svg)
    on_exit(fn -> File.rm(svg_path) end)

    upload = %Plug.Upload{path: svg_path, filename: "flow.svg", content_type: "image/svg+xml"}

    pub =
      conn
      |> put_req_header("authorization", "Bearer #{owner_token}")
      |> post("/api/v1/documents", %{
        "xml" => xml,
        "visibility" => "shared",
        "slug" => "doc-asset-fallback-test",
        "assets" => [upload]
      })
      |> json_response(201)

    slug = pub["document"]["slug"]
    asset_conn = conn |> get("/api/v1/documents/#{slug}/assets/flow.svg")

    assert asset_conn.status == 200
    assert asset_conn.resp_body =~ "<rect"
    assert ["image/svg+xml"] = get_resp_header(asset_conn, "content-type")
    assert ["default-src 'none'"] = get_resp_header(asset_conn, "content-security-policy")
    assert ["nosniff"] = get_resp_header(asset_conn, "x-content-type-options")
  end
end
