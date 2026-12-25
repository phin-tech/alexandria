defmodule Alexandria.ReviewDecisionsTest do
  use AlexandriaWeb.ConnCase, async: false
  import Phoenix.ChannelTest, except: [connect: 2, connect: 3]

  @moduletag :db

  alias Alexandria.{Accounts, Documents, Glossary, Publishing, YDoc}
  alias AlexandriaWeb.CollabSocket

  setup do
    old = for k <- [:renderer_adapter, :storage_dir, :allow_signups, :rate_limits, :client_ip_header], do: {k, Application.get_env(:alexandria, k)}
    dir = Path.join(System.tmp_dir!(), "alex_decisions_#{System.unique_integer([:positive])}")
    Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)
    Application.put_env(:alexandria, :storage_dir, dir)
    Application.put_env(:alexandria, :allow_signups, true)

    {:ok, owner} = Accounts.register_user(%{email: "owner@example.com", password: "password123"})
    {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"xml" => xml("One")})

    on_exit(fn ->
      with [{pid, _}] <- Registry.lookup(Alexandria.YDocRegistry, doc.id) do
        DynamicSupervisor.terminate_child(Alexandria.YDocSupervisor, pid)
      end

      File.rm_rf!(dir)
      Enum.each(old, fn {k, v} -> if v == nil, do: Application.delete_env(:alexandria, k), else: Application.put_env(:alexandria, k, v) end)
    end)

    {:ok, owner: owner, doc: doc}
  end

  defp xml(title) do
    ~s(<document version="1.0"><title>#{title}</title><section id="s1"><heading>H</heading><paragraph id="p1">Body</paragraph></section></document>)
  end

  defp user(email) do
    {:ok, user} = Accounts.register_user(%{email: email, password: "password123"})
    user
  end

  defp auth(user) do
    {:ok, _, token} = Accounts.create_api_token(user)
    build_conn() |> put_req_header("authorization", "Bearer " <> token)
  end

  defp sign_in(conn, email) do
    post(conn, "/session", %{"session" => %{"email" => email, "password" => "password123"}})
  end

  describe "email invites" do
    test "an unverified account needs the invite link", %{owner: owner, doc: doc} do
      {:ok, :invite, _, token} = Documents.create_invite(owner, doc, %{"email" => "guest@example.com", "role" => "editor"})
      guest = user("guest@example.com")

      conn = sign_in(build_conn(), guest.email)
      refute Documents.can_read?(guest, doc)

      # Someone already registered under the address is not added directly either.
      assert {:ok, :invite, _, _} = Documents.create_invite(owner, doc, %{"email" => guest.email, "role" => "viewer"})

      conn |> recycle() |> get("/invites/" <> token)
      assert Documents.can_edit?(guest, doc)
    end

    test "opening the link before signing in works", %{owner: owner, doc: doc} do
      {:ok, :invite, _, token} = Documents.create_invite(owner, doc, %{"email" => "x@example.com", "role" => "viewer"})
      guest = user("other@example.com")
      build_conn() |> get("/invites/" <> token) |> recycle() |> sign_in(guest.email)
      assert Documents.can_read?(guest, doc)
    end

    test "accounts made by an admin, or with sign-ups off, get their invites on sign-in", %{owner: owner, doc: doc} do
      for {email, make} <- [
            {"a@example.com", fn e -> Accounts.create_user_by_admin(%{email: e, password: "password123"}) end},
            {"b@example.com", fn e ->
               Application.put_env(:alexandria, :allow_signups, false)
               Accounts.register_user(%{email: e, password: "password123"})
             end}
          ] do
        {:ok, :invite, _, _} = Documents.create_invite(owner, doc, %{"email" => email, "role" => "viewer"})
        {:ok, guest} = make.(email)
        sign_in(build_conn(), email)
        assert Documents.can_read?(guest, doc)
      end
    end
  end

  describe "single sign-on linking" do
    defp claims(email), do: %{provider: "idp", subject: "sub-#{email}", email: email, email_verified: true, name: "Real"}

    test "takes an unverified account away from whoever registered it" do
      squatter = user("victim@example.com")
      {:ok, _} = squatter |> Ecto.Changeset.change(ai_base_url: "https://evil.example.com") |> Alexandria.Repo.update()
      {:ok, _, token} = Accounts.create_api_token(squatter)
      session = Accounts.create_session_token(squatter)

      assert {:ok, linked} = Accounts.find_or_create_oidc_user(claims("victim@example.com"))
      assert linked.id == squatter.id and linked.email_verified
      assert linked.ai_base_url == nil
      assert {:error, _} = Accounts.authenticate_user("victim@example.com", "password123")
      assert {:error, _} = Accounts.verify_api_token(token)
      assert {:error, _} = Accounts.verify_session_token(session)
    end

    test "leaves a trusted account's password and tokens alone" do
      {:ok, user} = Accounts.create_user_by_admin(%{email: "staff@example.com", password: "password123"})
      {:ok, _, token} = Accounts.create_api_token(user)
      assert {:ok, _} = Accounts.find_or_create_oidc_user(claims("staff@example.com"))
      assert {:ok, _} = Accounts.authenticate_user("staff@example.com", "password123")
      assert {:ok, _, _} = Accounts.verify_api_token(token)
    end
  end

  describe "glossary" do
    test "only admins and source document editors change approved terms", %{owner: owner, doc: doc} do
      other = user("other@example.com")
      {:ok, term} = Glossary.upsert_term(owner, %{"term" => "MCP", "definition" => "good", "source_document_id" => doc.id})
      assert term.status == "approved"

      create = &(auth(other) |> post("/api/v1/glossary", &1))
      assert create.(%{"term" => "mcp", "definition" => "bad"}) |> json_response(403)
      assert auth(other) |> patch("/api/v1/glossary/#{term.id}", %{"definition" => "bad"}) |> json_response(403)
      assert auth(other) |> delete("/api/v1/glossary/#{term.id}") |> json_response(403)
      assert Glossary.get_term(term.id).definition == "good"

      # Naming a document they cannot read does not help.
      body = create.(%{"term" => "AST", "definition" => "tree", "source_document_id" => doc.id}) |> json_response(201)
      assert %{"approval_required" => true, "term" => %{"id" => id, "status" => "proposed", "source_document_id" => nil}} = body

      assert auth(other) |> patch("/api/v1/glossary/#{id}", %{"definition" => "syntax tree"}) |> json_response(200)
      assert auth(other) |> patch("/api/v1/glossary/#{id}", %{"status" => "approved"}) |> json_response(403)

      {:ok, admin} = Accounts.set_admin(other, true)
      assert {:ok, %{status: "approved"}} = Glossary.approve_term(admin, Glossary.get_term(id))
      assert auth(owner) |> patch("/api/v1/glossary/#{term.id}", %{"definition" => "better"}) |> json_response(200)
    end
  end

  describe "rate limits" do
    setup do
      Application.put_env(:alexandria, :rate_limits, true)
      Application.put_env(:alexandria, :client_ip_header, "cf-connecting-ip")
    end

    defp from(ip), do: build_conn() |> put_req_header("cf-connecting-ip", ip)

    test "sign-in is limited per visitor" do
      ip = "203.0.113.#{System.unique_integer([:positive]) |> rem(250)}"
      try_token = fn ip -> post(from(ip), "/api/v1/auth/tokens", %{"email" => "a@b.c", "password" => "nope"}) end

      for _ <- 1..10, do: assert(try_token.(ip).status == 401)
      denied = try_token.(ip)
      assert json_response(denied, 429)["error"] == "rate_limited"
      assert [seconds] = get_resp_header(denied, "retry-after")
      assert String.to_integer(seconds) in 1..60

      # The browser form shares the counter; other visitors are unaffected.
      assert from(ip) |> sign_in("a@b.c") |> text_response(429)
      assert try_token.("198.51.100.7").status == 401
    end

    test "validation is limited" do
      ip = "192.0.2.#{System.unique_integer([:positive]) |> rem(250)}"
      codes = for _ <- 1..61, do: post(from(ip), "/api/v1/validate", %{"xml" => xml("T")}).status
      assert Enum.frequencies(codes) == %{200 => 60, 429 => 1}
    end
  end

  test "pages link to versioned scripts and styles that exist" do
    html = build_conn() |> get("/login") |> html_response(200)

    for path <- ["/app.js", "/app.css", "/theme.js"] do
      assert [url] = Regex.run(~r{#{Regex.escape(path)}\?v=\d+}, html)
      assert build_conn() |> get(url) |> response(200)
    end
  end

  describe "live drafts" do
    defp edit_draft(doc, owner) do
      {:ok, _} = YDoc.apply_agent_edit(doc, %{"action" => "set_meta", "field" => "title", "value" => "Draft"}, owner)
    end

    defp fresh(doc), do: Documents.get_document(doc.id)

    defp publish_draft(owner, doc, extra \\ %{}) do
      auth(owner)
      |> put_req_header("content-type", "application/json")
      |> post("/api/v1/documents/#{doc.id}/draft/publish_xml", Jason.encode!(Map.merge(%{xml: xml("Draft")}, extra)))
    end

    test "cannot silently replace a version published elsewhere", %{owner: owner, doc: doc} do
      edit_draft(doc, owner)
      {:ok, _} = Publishing.publish_version(owner, doc, %{"xml" => xml("Two")})
      assert {:ok, %{stale?: true, base_version: 1, revision: 0}} = YDoc.draft_status(fresh(doc))

      assert %{"error" => "stale_draft", "message" => "Version 2 " <> _} = publish_draft(owner, doc) |> json_response(409)
      assert publish_draft(owner, doc, %{overwrite: true}) |> json_response(201)
      assert {:ok, %{stale?: false, base_version: 3}} = YDoc.draft_status(fresh(doc))
      assert publish_draft(owner, doc) |> json_response(201)
    end

    test "status survives a restart, and an unused draft is never stale", %{owner: owner, doc: doc} do
      {:ok, _} = YDoc.draft_status(doc)
      {:ok, _} = Publishing.publish_version(owner, doc, %{"xml" => xml("Two")})
      assert {:ok, %{stale?: false}} = YDoc.draft_status(fresh(doc))

      edit_draft(doc, owner)
      {:ok, _} = Publishing.publish_version(owner, fresh(doc), %{"xml" => xml("Three")})
      [{pid, _}] = Registry.lookup(Alexandria.YDocRegistry, doc.id)
      ref = Process.monitor(pid)
      Process.exit(pid, :kill)
      assert_receive {:DOWN, ^ref, _, _, _}
      Alexandria.Eventually.wait_until(fn -> Registry.lookup(Alexandria.YDocRegistry, doc.id) == [] end)
      assert {:ok, %{stale?: true, base_version: 2}} = YDoc.draft_status(fresh(doc))
    end

    test "discarding starts over and shuts out browsers holding old content", %{owner: owner, doc: doc} do
      {:ok, _, token} = Accounts.create_api_token(owner)
      {:ok, socket} = Phoenix.ChannelTest.connect(CollabSocket, %{"token" => token})
      {:ok, _, channel} = subscribe_and_join(socket, "doc:#{doc.id}:collab", %{})
      Process.unlink(channel.channel_pid)
      ref = Process.monitor(channel.channel_pid)
      Phoenix.PubSub.subscribe(Alexandria.PubSub, YDoc.topic(doc))

      edit_draft(doc, owner)
      {:ok, old_update} = YDoc.encode_state_as_update(doc)
      {:ok, _} = Publishing.publish_version(owner, doc, %{"xml" => xml("Two")})
      doc_id = doc.id
      assert_receive {:version_published, ^doc_id}

      assert :ok = YDoc.reset_draft(doc, 0)
      assert_receive {:draft_reset, ^doc_id}
      assert_receive {:DOWN, ^ref, _, _, {:shutdown, :draft_reset}}
      assert {:error, :stale_draft} = YDoc.reset_draft(doc, 0)
      assert {:error, :stale_draft} = YDoc.apply_client_update(doc, old_update, owner, 0)
      assert {:ok, %{stale?: false, revision: 1, base_version: 2}} = YDoc.draft_status(fresh(doc))
      {:ok, ydoc} = YDoc.get_doc(doc)
      assert ydoc |> Yex.Doc.get_map("meta") |> Yex.Map.to_map() == %{}

      assert {:error, %{reason: "stale_draft"}} = subscribe_and_join(socket, "doc:#{doc.id}:collab", %{})
      assert {:ok, _, new} = subscribe_and_join(socket, "doc:#{doc.id}@1:collab", %{})
      Process.unlink(new.channel_pid)
      GenServer.stop(new.channel_pid)
    end
  end
end
