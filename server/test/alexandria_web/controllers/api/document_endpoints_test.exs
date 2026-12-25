defmodule AlexandriaWeb.API.DocumentEndpointsTest do
  use AlexandriaWeb.DocumentCase, async: false

  alias Alexandria.{Accounts, Annotations, Documents, Glossary, Publishing}

  defp header(conn, name), do: conn |> get_resp_header(name) |> List.first()

  defp upload(name, type, bytes) do
    path = Path.join(System.tmp_dir!(), "ep_#{System.unique_integer([:positive])}_#{name}")
    File.write!(path, bytes)
    on_exit(fn -> File.rm(path) end)
    %Plug.Upload{path: path, filename: name, content_type: type}
  end

  test "every document endpoint hides what the caller may not see", %{owner: owner, doc: doc} do
    stranger = bearer(user("stranger@example.com"))
    owner_conn = bearer(owner)

    reads = ~w(/versions /versions/1 /md /versions/1/source /versions/1/rendered /versions/1/manifest /versions/1/ast
               /versions/1/diff /versions/1/docx /backlinks /share-links /versions/1/assets/a.png /assets/a.png) ++ [""]

    for path <- reads do
      assert stranger |> get("/api/v1/documents/#{doc.id}#{path}") |> json_response(403), "GET #{path}"
      assert owner_conn |> get("/api/v1/documents/nope#{path}") |> json_response(404), "GET #{path}"
    end

    writes = [
      {:patch, ""},
      {:delete, ""},
      {:post, "/versions"},
      {:post, "/versions/1/restore"},
      {:post, "/fork"},
      {:post, "/share-links"},
      {:delete, "/share-links/#{Ecto.UUID.generate()}"},
      {:post, "/uploads"},
      {:post, "/agent-suggest"}
    ]

    for {method, path} <- writes do
      assert stranger |> dispatch(@endpoint, method, "/api/v1/documents/#{doc.id}#{path}", %{}) |> json_response(403), "#{method} #{path}"
      assert owner_conn |> dispatch(@endpoint, method, "/api/v1/documents/nope#{path}", %{}) |> json_response(404), "#{method} #{path}"
      assert build_conn() |> dispatch(@endpoint, method, "/api/v1/documents/#{doc.id}#{path}", %{}) |> json_response(401), "#{method} #{path}"
    end

    assert Documents.get_document(doc.id).latest_version == 1
  end

  test "lists, shows, updates and deletes", %{owner: owner, doc: doc} do
    conn = bearer(owner)
    id = doc.id
    assert %{"documents" => [%{"id" => ^id}]} = conn |> get("/api/v1/documents") |> json_response(200)
    assert %{"latest_version" => %{"version" => 1}} = conn |> get("/api/v1/documents/#{id}") |> json_response(200)

    body = %{"visibility" => "shared", "review_mode" => "review", "status" => "archived", "folder" => "RFCs", "is_template" => true, "webhook_url" => "https://example.com/h"}
    assert %{"document" => %{"visibility" => "shared"}} = conn |> patch("/api/v1/documents/#{id}", body) |> json_response(200)
    assert %{review_mode: "review", status: "archived", folder: "RFCs", is_template: true} = Documents.get_document(id)

    assert %{"error" => "validation_failed"} = conn |> patch("/api/v1/documents/#{id}", %{"visibility" => "secret"}) |> json_response(422)

    assert %{"deleted" => true} = conn |> delete("/api/v1/documents/#{id}") |> json_response(200)
    assert Documents.get_document(id) == nil
  end

  test "publishing reports validation errors for new documents and versions", %{owner: owner, doc: doc} do
    conn = bearer(owner)

    for path <- ["/api/v1/documents", "/api/v1/documents/#{doc.id}/versions"] do
      assert %{"error" => "validation_failed", "errors" => [_ | _]} = conn |> post(path, %{"xml" => "<nope/>"}) |> json_response(422)
    end

    file = upload("doc.xml", "application/xml", xml("From file"))
    assert %{"version" => %{"version" => 2, "title" => "From file"}} = conn |> post("/api/v1/documents/#{doc.id}/versions", %{"xml" => file}) |> json_response(201)
  end

  test "a failing renderer is reported as such", %{owner: owner, doc: doc} do
    defmodule BrokenRenderer do
      @behaviour Alexandria.Renderer
      def render(_, _, _), do: {:error, {:renderer_exit, 3, "boom"}}
    end

    Application.put_env(:alexandria, :renderer_adapter, BrokenRenderer)

    for path <- ["/api/v1/documents", "/api/v1/documents/#{doc.id}/versions"] do
      assert %{"error" => "render_failed", "message" => "Renderer exited with status 3: boom"} =
               owner |> bearer() |> post(path, %{"xml" => xml("X")}) |> json_response(500)
    end

    assert %{"error" => "render_failed"} = owner |> bearer() |> get("/api/v1/documents/#{doc.id}/versions/1/rendered?reader=1") |> json_response(500)
  end

  test "diff, restore and fork", %{owner: owner, doc: doc} do
    publish_v2(owner, doc)
    conn = bearer(owner)
    base = "/api/v1/documents/#{doc.id}"

    diff = conn |> get("#{base}/versions/2/diff") |> json_response(200)
    assert %{"from_version" => 1, "to_version" => 2, "identical" => false} = diff
    assert diff["unified_diff"] =~ "+++ v2"
    assert conn |> get("#{base}/versions/9/diff") |> json_response(404)

    assert %{"version" => %{"version" => 3, "title" => "One"}} = conn |> post("#{base}/versions/1/restore") |> json_response(201)
    assert conn |> post("#{base}/versions/9/restore") |> json_response(404)

    assert %{"document" => %{"id" => copy}} = conn |> post("#{base}/fork", %{"folder" => "Copies"}) |> json_response(201)
    assert %{folder: "Copies", visibility: "private"} = Documents.get_document(copy)
  end

  test "share links are created, listed without their token, and revoked", %{owner: owner, doc: doc} do
    conn = bearer(owner)
    path = "/api/v1/documents/#{doc.id}/share-links"

    assert %{"share_link" => %{"id" => id, "token" => token, "expires_at" => expires}} =
             conn |> post(path, %{"label" => "Board", "expires_in_days" => 7}) |> json_response(201)

    assert is_binary(expires)
    listed = conn |> get(path) |> json_response(200)
    assert [%{"id" => ^id, "label" => "Board"}] = listed["share_links"]
    refute inspect(listed) =~ token

    assert %{"revoked" => true} = conn |> delete("#{path}/#{id}") |> json_response(200)
    assert {:error, _} = Documents.verify_share_token(token)
  end

  describe "formats" do
    test "versions, Markdown, DOCX and backlinks", %{owner: owner, doc: doc} do
      conn = bearer(owner)
      base = "/api/v1/documents/#{doc.id}"

      assert %{"versions" => [%{"version" => 1}]} = conn |> get("#{base}/versions") |> json_response(200)
      assert %{"version" => %{"version" => 1}} = conn |> get("#{base}/versions/1") |> json_response(200)
      assert conn |> get("#{base}/versions/9") |> json_response(404)
      assert %{"backlinks" => []} = conn |> get("#{base}/backlinks") |> json_response(200)

      md = get(conn, "#{base}/md")
      assert md.status == 200 and md.resp_body =~ "Body"
      assert header(md, "content-type") == "text/markdown; charset=utf-8"
      assert header(md, "x-content-type-options") == "nosniff"

      docx = get(conn, "#{base}/versions/1/docx")
      assert <<"PK", _::binary>> = docx.resp_body
      assert header(docx, "content-disposition") =~ ~r/filename="[\w-]+-v1\.docx"/
      assert conn |> get("#{base}/versions/9/docx") |> json_response(404)
    end

    test "a Markdown document's source and Markdown are what was published", %{owner: owner} do
      md = "# Title\n\nText\n"
      {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"kind" => "markdown", "markdown" => md})

      for path <- ["md", "versions/1/source"] do
        assert owner |> bearer() |> get("/api/v1/documents/#{doc.id}/#{path}") |> response(200) == md
      end
    end

    test "HTML reports are never served inline on this origin", %{owner: owner} do
      {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"kind" => "html", "html" => "<!DOCTYPE html><html><head><title>R</title></head><body>x</body></html>"})
      conn = bearer(owner)
      base = "/api/v1/documents/#{doc.id}"

      assert conn |> get("#{base}/md") |> response(406)
      assert conn |> get("#{base}/versions/1/rendered") |> redirected_to() =~ "http://127.0.0.1:4003"

      for path <- ["versions/1/rendered?download=1", "versions/1/source"] do
        download = get(conn, "#{base}/#{path}")
        assert header(download, "content-disposition") =~ "attachment"
        assert header(download, "content-security-policy") =~ "default-src 'none'"
      end
    end

    test "missing artifacts are a 404", %{owner: owner, doc: doc} do
      File.rm_rf!(Application.get_env(:alexandria, :storage_dir))
      for path <- ~w(md versions/1/source versions/1/rendered versions/1/rendered?standalone=1 versions/1/rendered?reader=1 versions/1/manifest versions/1/ast) do
        assert owner |> bearer() |> get("/api/v1/documents/#{doc.id}/#{path}") |> json_response(404), path
      end
    end
  end

  describe "the reader view" do
    defmodule CapturingRenderer do
      @behaviour Alexandria.Renderer
      def render(ast, manifest, opts) do
        if opts[:reader_header], do: send(Application.get_env(:alexandria, :capture_pid), {:rendered, opts})
        Alexandria.Test.MockRenderer.render(ast, manifest, opts)
      end
    end

    test "passes the header, visible annotations and approved glossary to the renderer", %{owner: owner, doc: doc} do
      Application.put_env(:alexandria, :capture_pid, self())
      on_exit(fn -> Application.delete_env(:alexandria, :capture_pid) end)
      Application.put_env(:alexandria, :renderer_adapter, CapturingRenderer)

      {:ok, root} = Annotations.create(owner, doc, %{"node_id" => "p1", "body" => "Original", "kind" => "revision", "origin" => %{"harness" => "pi"}})
      {:ok, _} = Annotations.review(owner, doc, root, %{"status" => "revised", "resolution_body" => "Resolved"})
      {:ok, _reply} = Annotations.create(owner, doc, %{"node_id" => "p1", "body" => "Reply", "parent_id" => root.id})
      {:ok, rejected} = Annotations.create(owner, doc, %{"node_id" => "p1", "body" => "No", "kind" => "revision"})
      {:ok, _} = Annotations.review(owner, doc, rejected, %{"status" => "rejected"})
      {:ok, admin} = owner |> Accounts.set_admin(true)
      {:ok, _} = Glossary.upsert_term(admin, %{"term" => "mTLS", "definition" => "Mutual TLS"})

      conn = owner |> bearer() |> get("/api/v1/documents/#{doc.id}/versions/1/rendered?reader=1")
      assert conn.status == 200 and conn.resp_body =~ "Reader Bar"
      assert header(conn, "content-security-policy") =~ "default-src 'none'"

      assert_received {:rendered, opts}
      assert opts[:interactive] == false
      assert opts[:asset_base_url] == "/api/v1/documents/#{doc.id}/versions/1/assets/"
      assert %{"version" => 1, "visibility" => "private", "back_url" => "/documents/" <> _} = opts[:reader_header]
      root_id = root.id
      assert [%{"id" => ^root_id, "body" => "Resolved", "status" => "revised", "origin_label" => "pi"}] = opts[:annotations]
      assert [_] = opts[:global_glossary]
    end
  end

  describe "images" do
    @png <<137, 80, 78, 71, 13, 10, 26, 10, 0>>

    test "uploads are checked, stored and served safely", %{owner: owner, doc: doc} do
      conn = bearer(owner)
      path = "/api/v1/documents/#{doc.id}/uploads"

      assert %{"url" => url, "content_type" => "image/png"} = conn |> post(path, %{"file" => upload("a.png", "image/png", @png)}) |> json_response(201)
      served = get(conn, url)
      assert served.resp_body == @png
      assert header(served, "content-type") == "image/png"
      assert header(served, "content-security-policy") == "default-src 'none'"

      svg = ~s(<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1 1"><rect width="1" height="1"/></svg>)
      assert %{"content_type" => "image/svg+xml"} = conn |> post(path, %{"file" => upload("a.svg", "image/svg+xml", svg)}) |> json_response(201)

      for {file, status, error} <- [
            {upload("a.exe", "application/octet-stream", "x"), 422, "unsupported_media_type"},
            {upload("b.svg", "image/svg+xml", "not svg"), 422, "invalid_svg"},
            {upload("b.excalidraw", "application/json", "nope"), 422, "invalid_excalidraw"},
            {upload("big.png", "image/png", :binary.copy("x", 10 * 1024 * 1024 + 1)), 413, "file_too_large"},
            {"not a file", 400, "missing_file"}
          ] do
        assert %{"error" => ^error} = conn |> post(path, %{"file" => file}) |> json_response(status)
      end
    end

    test "unsafe names are refused", %{owner: owner, doc: doc} do
      conn = bearer(owner)
      assert conn |> get("/api/v1/documents/#{doc.id}/assets/..secret") |> json_response(400)
      assert conn |> get("/api/v1/documents/#{doc.id}/versions/1/assets/..%2F..%2Fsecret") |> json_response(400)
      assert conn |> get("/api/v1/documents/#{doc.id}/assets/missing.png") |> json_response(404)
    end

    test "the standalone export inlines this document's images only", %{owner: owner, doc: doc} do
      conn = bearer(owner)
      %{"url" => url} = conn |> post("/api/v1/documents/#{doc.id}/uploads", %{"file" => upload("a.png", "image/png", @png)}) |> json_response(201)

      version = Documents.get_version(doc, "latest")
      missing = "/api/v1/documents/#{doc.id}/assets/missing.png"
      :ok = Alexandria.Storage.put(version.rendered_key, ~s(<img src="#{url}"><img src="#{missing}"><img src="https://example.com/x.png">))

      page = get(conn, "/api/v1/documents/#{doc.id}/versions/1/rendered?standalone=1")
      assert page.resp_body =~ "data:image/png;base64," <> Base.encode64(@png)
      assert page.resp_body =~ missing and page.resp_body =~ "https://example.com/x.png"
      assert header(page, "content-security-policy") =~ "img-src data:"
      assert header(page, "content-disposition") == nil

      assert conn |> get("/api/v1/documents/#{doc.id}/versions/1/rendered?download=1") |> header("content-disposition") =~ "-v1.html"
    end
  end

  test "agent-suggest explains that no AI provider is set up", %{owner: owner, doc: doc} do
    assert %{"error" => "ai_not_configured"} = owner |> bearer() |> post("/api/v1/documents/#{doc.id}/agent-suggest", %{"quote" => "x"}) |> json_response(428)
  end
end
