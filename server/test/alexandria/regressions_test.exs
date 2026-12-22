defmodule Alexandria.RegressionsTest do
  use AlexandriaWeb.ConnCase, async: false
  import Phoenix.ChannelTest, except: [connect: 2, connect: 3]

  @moduletag :db
  @endpoint AlexandriaWeb.Endpoint

  alias Alexandria.{Accounts, Annotations, Documents, Markdown, Publishing}
  alias Alexandria.XML.{SvgSanitizer, Validator}

  # Lets a test act between "version number chosen" and "artifacts written".
  defmodule GateRenderer do
    @behaviour Alexandria.Renderer
    def render(ast, manifest, opts) do
      if fun = Process.delete(:gate), do: fun.()

      with {:ok, html} <- Alexandria.Test.MockRenderer.render(ast, manifest, opts) do
        {:ok, html <> "<img src=\"#{opts[:asset_base_url]}pic.png\">"}
      end
    end
  end

  setup do
    old_renderer = Application.get_env(:alexandria, :renderer_adapter)
    old_dir = Application.get_env(:alexandria, :storage_dir)
    dir = Path.join(System.tmp_dir!(), "alex_regress_#{System.unique_integer([:positive])}")
    Application.put_env(:alexandria, :renderer_adapter, GateRenderer)
    Application.put_env(:alexandria, :storage_dir, dir)

    on_exit(fn ->
      File.rm_rf!(dir)
      Application.put_env(:alexandria, :renderer_adapter, old_renderer)
      Application.put_env(:alexandria, :storage_dir, old_dir)
    end)

    {:ok, owner} = Accounts.register_user(%{email: "owner@example.com", password: "password123"})
    {:ok, owner: owner, dir: dir}
  end

  defp xml(title) do
    """
    <document version="1.0"><title>#{title}</title><section id="s1"><heading>H</heading>
    <paragraph id="p1">Body #{title}</paragraph><figure id="f1"><caption>c</caption></figure></section></document>
    """
    |> String.replace(~s(<figure id="f1"><caption>c</caption></figure>), ~s(<figure id="f1" src="pic.png" alt="pic"/>))
  end

  defp png(data \\ "PNGDATA"), do: %{name: "pic.png", content_type: "image/png", data: data}

  defp auth(user) do
    {:ok, _, token} = Accounts.create_api_token(user)
    build_conn() |> put_req_header("authorization", "Bearer " <> token) |> put_req_header("content-type", "application/json")
  end

  defp files(dir, doc), do: Path.wildcard("#{dir}/documents/#{doc.id}/**/*.*")

  describe "publishing" do
    test "a losing concurrent publish leaves the winner intact and no files behind", %{owner: owner, dir: dir} do
      {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"xml" => xml("One")})
      parent = self()

      Process.put(:gate, fn ->
        send(parent, {:winner, Publishing.publish_version(owner, doc, %{"xml" => xml("WINNER")}), length(files(dir, doc))})
      end)

      assert {:error, :version_conflict} = Publishing.publish_version(owner, doc, %{"xml" => xml("LOSER")})
      assert_received {:winner, {:ok, %{version: v2}}, count}

      {:ok, stored} = Documents.read_artifact(v2.xml_key)
      assert stored =~ "WINNER"
      assert Base.encode16(:crypto.hash(:sha256, stored), case: :lower) == v2.content_sha256
      assert length(files(dir, doc)) == count
    end

    test "restore, fork and proposal incorporation keep assets", %{owner: owner} do
      {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"xml" => xml("One"), "assets" => [png()]})
      {:ok, %{version: restored, document: doc}} = Publishing.restore_version(owner, doc, 1)
      assert [%{name: "pic.png"}] = restored.assets

      {:ok, ann} = Annotations.create(owner, doc, %{"node_id" => "p1", "kind" => "definition", "term" => "Body", "body" => "x"})
      {:ok, _} = Annotations.review(owner, doc, ann, %{"status" => "accepted"})
      {:ok, %{version: v3}} = Publishing.incorporate_proposals(owner, doc, %{})
      assert [%{name: "pic.png"}] = v3.assets

      {:ok, %{document: fork}} = Publishing.duplicate_document(owner, doc)
      assert auth(owner) |> get("/api/v1/documents/#{fork.id}/versions/1/assets/pic.png") |> response(200) == "PNGDATA"
    end

    test "a fork carries images uploaded through the editor", %{owner: owner} do
      {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"xml" => xml("One")})
      :ok = Alexandria.Storage.put("documents/#{doc.id}/assets/pic.png", "UPLOAD", [])
      {:ok, %{document: fork}} = Publishing.duplicate_document(owner, doc)
      assert auth(owner) |> get("/api/v1/documents/#{fork.id}/versions/1/assets/pic.png") |> response(200) == "UPLOAD"
    end

    test "deleting a document deletes its files", %{owner: owner, dir: dir} do
      {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"xml" => xml("One")})
      assert files(dir, doc) != []
      {:ok, _} = Documents.delete_document(owner, doc)
      assert files(dir, doc) == []
    end
  end

  describe "editor publish" do
    test "accepts the payload app.js sends and keeps assets", %{owner: owner} do
      js = File.read!(Application.app_dir(:alexandria, "priv/static/app.js"))
      [_, key, value] = Regex.run(~r/provenance: \{ (\w+): "([^"]+)" \}/, js)
      {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"xml" => xml("One"), "assets" => [png()]})

      body =
        auth(owner)
        |> post("/api/v1/documents/#{doc.id}/draft/publish_xml", Jason.encode!(%{xml: xml("Two"), provenance: %{key => value}}))
        |> json_response(201)

      assert [%{"name" => "pic.png"}] = body["version"]["assets"]
    end

    test "publishes a Markdown document as Markdown", %{owner: owner} do
      {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"kind" => "markdown", "markdown" => "# Hi\n\n## A\n\nText"})

      auth(owner)
      |> post("/api/v1/documents/#{doc.id}/draft/publish_xml", Jason.encode!(%{xml: xml("Edited")}))
      |> json_response(201)

      doc = Documents.get_document(doc.id)
      assert {doc.kind, doc.title, doc.latest_version} == {"markdown", "Edited", 2}
      {:ok, md} = Documents.read_artifact(Documents.get_version(doc, "latest").markdown_key)
      assert md =~ "Body Edited"
    end

    test "Markdown source round-trips every block and footnote unchanged" do
      md = """
      ---
      summary: "A sum"
      tags: [x, y]
      ---
      # Kitchen

      Intro **bold**, `code`, [link](https://e.com).

      ## One

      > [!NOTE]
      > callout

      - a
      - b

      | A | B |
      |---|--:|
      | 1 | 2 |

      ```mermaid
      graph TD; A-->B
      ```

      ![alt](pic.png)

      ### Nested

      Text[^1].

      [^1]: A footnote.
      """

      {:ok, %{ast: ast}} = Markdown.validate(md)
      assert {:ok, %{ast: ^ast}} = Markdown.validate(Markdown.to_source(ast))
    end

    test "Markdown source keeps title, subtitle, summary and tags" do
      source = """
      <document version="1.0"><title>T: "q"</title><subtitle>Sub: x</subtitle>
      <summary>Sum <strong>bold</strong></summary><meta><tag>a b</tag></meta>
      <section id="s1"><heading>Head</heading><paragraph id="p1">One</paragraph><paragraph id="p2">Two</paragraph></section></document>
      """

      {:ok, %{ast: ast}} = Validator.validate(source)
      {:ok, %{ast: once}} = Markdown.validate(Markdown.to_source(ast))
      {:ok, %{ast: twice}} = Markdown.validate(Markdown.to_source(once))

      assert once["title"] == ast["title"]
      assert once["subtitle"] == ast["subtitle"]
      assert once["meta"]["tags"] == ast["meta"]["tags"]
      assert inspect(once["summary"]) =~ "Sum"
      assert length(once["sections"]) == length(ast["sections"])
      # Repeated editor publishes must not drift.
      assert twice == once
    end
  end

  describe "untrusted XML names" do
    test "never become atoms" do
      u = System.unique_integer([:positive])

      docs = [
        ~s(<document version="1.0" za#{u}="1"><title>x</title></document>),
        ~s(<document version="1.0"><zb#{u}/></document>),
        ~s(<document version="1.0"><title>x</zc#{u}></document>),
        ~s(<document version="1.0"><p:zd#{u}/></document>),
        ~s(<?zf#{u} x?><document version="1.0"><title>x</title></document>),
        ~s(<?xml version="1.0" encoding="zg#{u}"?><document version="1.0"><title>x</title></document>),
        ~s(<document version="1.0"><title>&zh#{u};</title></document>),
        ~s(<document version="1.0" lang="&zi#{u};"><title>x</title></document>)
      ]

      svgs = Enum.map(docs, &String.replace(&1, ["<document version=\"1.0\"", "</document"], fn "</" <> _ -> "</svg"; _ -> "<svg" end))
      svgs = [~s(<svg xmlns="http://e/zj#{u}" xmlns:q="http://e/zk#{u}"><q:r/></svg>) | svgs]

      # Load the modules and error paths first.
      Validator.validate(~s(<document version="1.0"><title>x</title></document>))
      SvgSanitizer.sanitize_svg(~s(<svg><rect/></svg>))

      Enum.each(docs, &Validator.validate/1)
      Enum.each(svgs, &SvgSanitizer.sanitize_svg/1)

      for text <- docs ++ svgs, [name] <- Regex.scan(~r/z[a-k]#{u}/, text) do
        for candidate <- [name, "p:" <> name, "http://e/" <> name] do
          assert_raise ArgumentError, fn -> String.to_existing_atom(candidate) end
        end
      end
    end

    test "SVGs keep one namespace, allowed shapes, and nothing else" do
      svg = ~s(<?xml version="1.0"?>\n<svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" data-a='>'><foo><rect/></foo><circle r="2"/><!-- <x> --></svg>)
      assert {:ok, clean} = SvgSanitizer.sanitize_svg(svg)
      assert clean == ~s(<svg xmlns="http://www.w3.org/2000/svg"><circle r="2"/></svg>)
      assert {:ok, _} = SvgSanitizer.sanitize_svg("<svg/>")
    end

    test "errors report the real line and CDATA survives" do
      assert {:error, [%{code: "unknown_attribute", line: 3}]} =
               Validator.validate("<?xml version=\"1.0\"?>\n<document version=\"1.0\">\n<title nope=\"1\">x</title></document>")

      assert {:ok, _} =
               Validator.validate(~s(<document version="1.0"><title>x</title><section id="s"><heading>h</heading><code id="c"><![CDATA[<a b="c">]]></code></section></document>))
    end
  end

  describe "accounts" do
    test "a password reset revokes sessions and API tokens", %{owner: owner} do
      session = Accounts.create_session_token(owner)
      {:ok, _, token} = Accounts.create_api_token(owner)
      assert {:ok, _} = Accounts.verify_session_token(session)

      {:ok, updated} = Accounts.reset_user_password(owner, "brandnewpw1")
      assert {:error, :invalid} = Accounts.verify_session_token(session)
      assert {:error, :invalid_token} = Accounts.verify_api_token(token)
      assert {:ok, _} = Accounts.verify_session_token(Accounts.create_session_token(updated))
    end

    test "deleting a user who owns documents is refused, not a crash", %{owner: owner} do
      {:ok, _} = Publishing.publish_new(owner, %{"xml" => xml("One")})
      assert {:error, %Ecto.Changeset{errors: [documents: _]}} = Accounts.delete_user(owner)
      assert Accounts.get_user(owner.id)
    end
  end

  describe "access" do
    test "a reply to an unknown parent is a validation error", %{owner: owner} do
      {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"xml" => xml("One")})
      params = Jason.encode!(%{node_id: "p1", body: "x", parent_id: Ecto.UUID.generate()})
      body = auth(owner) |> post("/api/v1/documents/#{doc.id}/annotations", params) |> json_response(422)
      assert [%{"path" => "parent_id"}] = body["errors"]
    end

    test "anonymous readers never see email addresses", %{owner: owner} do
      {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"xml" => xml("One"), "visibility" => "shared"})
      {:ok, _} = Annotations.create(owner, doc, %{"node_id" => "p1", "body" => "hi"})
      api = "/api/v1/documents/#{doc.id}"

      for path <- [api, "#{api}/versions", "#{api}/versions/1", "#{api}/versions/1/manifest", "#{api}/annotations",
                   "#{api}/versions/1/rendered?reader=1", "/documents/#{doc.id}"] do
        refute build_conn() |> get(path) |> response(200) =~ owner.email, path
      end

      assert auth(owner) |> get("#{api}/versions/1/manifest") |> response(200) =~ owner.email
    end

    test "share links serve the images of a private document", %{owner: owner} do
      {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"xml" => xml("One"), "assets" => [png()]})
      {:ok, link, token} = Documents.create_share_link(owner, doc)

      for page <- ["/s/#{token}", "/embed/s/#{token}"] do
        [_, src] = Regex.run(~r/src="([^"]+pic\.png)"/, build_conn() |> get(page) |> response(200))
        assert build_conn() |> get(src) |> response(200) == "PNGDATA"
      end

      :ok = Documents.revoke_share_link(owner, doc, link.id)
      assert build_conn() |> get("/s/#{token}/assets/pic.png") |> response(404)
    end

    test "open collaboration channels follow role changes", %{owner: owner} do
      Process.flag(:trap_exit, true)
      {:ok, editor} = Accounts.register_user(%{email: "ed@example.com", password: "password123"})
      {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"xml" => xml("One")})
      {:ok, _} = Documents.upsert_collaborator(owner, doc, %{"email" => editor.email, "role" => "editor"})

      {:ok, _, token} = Accounts.create_api_token(editor)
      {:ok, socket} = Phoenix.ChannelTest.connect(AlexandriaWeb.CollabSocket, %{"token" => token})
      {:ok, %{can_edit: true}, socket} = subscribe_and_join(socket, "doc:#{doc.id}:collab", %{})

      {:ok, _} = Documents.upsert_collaborator(owner, doc, %{"email" => editor.email, "role" => "viewer"})
      assert %{assigns: %{can_edit: false, can_comment: false}} = :sys.get_state(socket.channel_pid)

      ref = Process.monitor(socket.channel_pid)
      {:ok, _} = Documents.remove_collaborator(owner, doc, editor.id)
      assert_receive {:DOWN, ^ref, :process, _, {:shutdown, :access_revoked}}

      [{pid, _}] = Registry.lookup(Alexandria.YDocRegistry, doc.id)
      DynamicSupervisor.terminate_child(Alexandria.YDocSupervisor, pid)
    end
  end
end
