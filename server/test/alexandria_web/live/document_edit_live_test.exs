defmodule AlexandriaWeb.DocumentEditLiveTest do
  use AlexandriaWeb.DocumentCase, async: false

  import Phoenix.LiveViewTest

  alias Alexandria.{Annotations, Documents, Glossary, Publishing, YDoc}

  defp open(user, doc) do
    {:ok, view, _html} = live(sign_in(user), "/documents/#{doc.id}/edit")
    view
  end

  # The editor hook sends its events on the hook element and waits for the reply.
  defp editor_push(view, event, params) do
    view |> element("[phx-hook=TipTapEditor]") |> render_hook(event, params)
    assert_reply(view, reply)
    reply
  end

  defp config(view) do
    [json] = view |> element("#tiptap-editor-config") |> render() |> LazyHTML.from_fragment() |> LazyHTML.attribute("data-config")
    Jason.decode!(json)
  end

  defp create(view, attrs), do: editor_push(view, "editor_create_annotation", Map.merge(%{"node_id" => "p1", "body" => "Hello"}, attrs))

  describe "opening the editor" do
    test "the config carries the document, the role and the draft state", %{owner: owner, doc: doc} do
      config = owner |> open(doc) |> config()

      assert config["docId"] == doc.id
      assert config["role"] == "author"
      assert config["version"] == 1
      assert config["initialAst"]["title"] == "One"
      assert config["user"]["id"] == owner.id
      assert %{"stale" => false} = config["draft"]
    end

    test "readers can view a shared document but not open the editor", %{doc: doc, conn: conn} do
      assert {:error, {:redirect, %{to: "/"}}} = live(conn, "/documents/#{doc.id}")
      {:ok, _} = Documents.update_visibility(doc, "shared")

      {:ok, view, _} = live(conn, "/documents/#{doc.id}")
      assert %{"role" => "viewer", "user" => %{"id" => "anon", "name" => "Viewer"}} = config(view)

      # Commenting needs an account, and then a role.
      assert {:error, {:redirect, %{to: "/login"}}} = live(conn, "/documents/#{doc.id}/edit")
      to = "/documents/#{doc.id}"
      assert {:error, {:redirect, %{to: ^to}}} = live(sign_in(user("reader@example.com")), "/documents/#{doc.id}/edit")
      assert {:error, {:redirect, %{to: "/", flash: %{"error" => "Document not found."}}}} = live(conn, "/documents/nope")
    end

    test "an HTML report opens in the report viewer and takes comments", %{owner: owner} do
      {:ok, %{document: report}} =
        Publishing.publish_new(owner, %{"kind" => "html", "html" => "<!DOCTYPE html><html><head><title>R</title></head><body>x</body></html>"})

      view = open(owner, report)
      refute has_element?(view, "[phx-hook=TipTapEditor]")

      render_click(view, "report_add_comment", %{"body" => "Looks right"})
      assert [%{body: "Looks right"}] = Annotations.list(report, %{})

      # Changes made elsewhere reach the open page.
      {:ok, _} = Annotations.create(owner, report, %{"node_id" => "document", "body" => "From elsewhere"})
      send(view.pid, {:annotations_updated, report.id})
      send(view.pid, :glossary_updated)
      assert render(view) =~ "Looks right"
    end
  end

  describe "annotations" do
    test "a comment is saved against the version on screen and broadcast", %{owner: owner, doc: doc} do
      view = open(owner, doc)
      other = open(member(owner, doc, "commenter"), doc)

      assert %{ok: true, annotation: %{id: id, status: "open", kind: "comment", node_id: "p1"}} = create(view, %{"anchor_quote" => "Body"})
      assert %{version_number: 1, anchor_quote: "Body"} = Annotations.get(doc, id)
      assert_push_event(other, "annotations_updated", %{annotations: [%{id: ^id}]})

      assert %{ok: true, annotation: %{parent_id: ^id}} =
               editor_push(view, "editor_reply_annotation", %{"parent_id" => id, "node_id" => "p1", "body" => "Reply"})
    end

    test "invalid input is reported, not raised", %{owner: owner, doc: doc} do
      view = open(owner, doc)
      assert %{ok: false, error: error} = create(view, %{"body" => ""})
      assert error =~ "body"
      assert %{ok: false, error: _} = editor_push(view, "editor_reply_annotation", %{"parent_id" => Ecto.UUID.generate(), "node_id" => "p1", "body" => "x"})
    end

    test "in direct mode an editor's definition is accepted at once, a commenter's waits", %{owner: owner, doc: doc} do
      {:ok, doc} = Documents.update_review_mode(doc, "direct")
      definition = %{"kind" => "definition", "term" => "mTLS", "body" => "Mutual TLS"}

      assert %{annotation: %{status: "accepted"}} = owner |> open(doc) |> create(definition)
      commenter = member(owner, doc, "commenter")
      assert %{annotation: %{status: "open"}} = commenter |> open(doc) |> create(definition)
    end

    test "in review mode even the owner's definition waits, and is not made global", %{owner: owner, doc: doc} do
      {:ok, doc} = Documents.update_review_mode(doc, "review")

      assert %{annotation: %{status: "open"}} =
               owner |> open(doc) |> create(%{"kind" => "definition", "term" => "mTLS", "body" => "Mutual TLS", "save_global" => true})

      assert Glossary.list_terms() == []
    end

    test "save_global adds an accepted definition to the shared glossary", %{owner: owner, doc: doc} do
      {:ok, doc} = Documents.update_review_mode(doc, "direct")
      view = open(owner, doc)
      create(view, %{"kind" => "definition", "term" => "mTLS", "body" => "Mutual TLS", "save_global" => true})

      assert [%{term: "mTLS"}] = Glossary.list_terms()
      assert_push_event(view, "global_glossary_updated", %{globalGlossary: [%{term: "mTLS"}]})
    end

    test "only editors can review; a review can promote the definition", %{owner: owner, doc: doc} do
      commenter = open(member(owner, doc, "commenter"), doc)
      %{annotation: %{id: id}} = create(commenter, %{"kind" => "definition", "term" => "mTLS", "body" => "Mutual TLS"})
      review = %{"id" => id, "status" => "accepted", "promote_global" => true}

      assert %{ok: false, error: "Only authors and editors can review annotations."} = editor_push(commenter, "editor_review_annotation", review)

      view = open(owner, doc)
      assert %{ok: false, error: "Annotation not found."} = editor_push(view, "editor_review_annotation", %{review | "id" => Ecto.UUID.generate()})
      assert %{ok: false, error: _} = editor_push(view, "editor_review_annotation", %{review | "status" => "bogus"})
      assert %{ok: true, annotation: %{status: "accepted"}} = editor_push(view, "editor_review_annotation", review)
      assert [%{term: "mTLS"}] = Glossary.list_terms()
    end

    test "deleting is limited to those allowed to", %{owner: owner, doc: doc} do
      view = open(owner, doc)
      %{annotation: %{id: id}} = create(view, %{})
      commenter = open(member(owner, doc, "commenter"), doc)

      assert %{ok: false, error: "Not authorized to delete."} = editor_push(commenter, "editor_delete_annotation", %{"id" => id})
      assert %{ok: true} = editor_push(view, "editor_delete_annotation", %{"id" => id})
      assert %{ok: false, error: "Annotation not found."} = editor_push(view, "editor_delete_annotation", %{"id" => id})
    end

    test "promoting reports why it was refused", %{owner: owner, doc: doc} do
      view = open(owner, doc)
      %{annotation: %{id: comment}} = create(view, %{})
      %{annotation: %{id: definition}} = create(view, %{"kind" => "definition", "term" => "mTLS", "body" => "Mutual TLS"})

      assert %{ok: false, error: "Only definition annotations can be promoted."} = editor_push(view, "editor_promote_global", %{"id" => comment})
      assert %{ok: false, error: "Definition not found."} = editor_push(view, "editor_promote_global", %{"id" => Ecto.UUID.generate()})
      assert %{ok: true, term: %{term: "mTLS"}} = editor_push(view, "editor_promote_global", %{"id" => definition})
    end

    test "an anonymous reader cannot promote", %{doc: doc, conn: conn} do
      {:ok, _} = Documents.update_visibility(doc, "shared")
      {:ok, view, _} = live(conn, "/documents/#{doc.id}")
      assert %{ok: false, error: "Sign in to promote" <> _} = editor_push(view, "editor_promote_global", %{"id" => Ecto.UUID.generate()})
    end
  end

  describe "drafts and publishing" do
    test "publishing elsewhere is announced to the open editor", %{owner: owner, doc: doc} do
      view = open(owner, doc)
      publish_v2(owner, doc)
      assert_push_event(view, "version_published", %{version: 2, draft: %{revision: _}})
    end

    test "only editors can discard the draft, which tells every open page", %{owner: owner, doc: doc} do
      commenter = open(member(owner, doc, "commenter"), doc)
      assert %{ok: false, error: "Only editors can discard the draft."} = editor_push(commenter, "editor_reset_draft", %{"revision" => 0})

      view = open(owner, doc)
      {:ok, %{revision: revision}} = YDoc.draft_status(doc)
      assert %{ok: true} = editor_push(view, "editor_reset_draft", %{"revision" => revision})
      assert_push_event(commenter, "draft_reset", %{})

      # The draft this page knew about is gone already.
      assert %{ok: true} = editor_push(view, "editor_reset_draft", %{"revision" => revision + 50})
      assert_push_event(view, "draft_reset", %{})
    end

    test "messages about other documents are ignored", %{owner: owner, doc: doc} do
      view = open(owner, doc)
      send(view.pid, {:annotations_updated, Ecto.UUID.generate()})
      send(view.pid, :something_else)
      render(view)
      refute_push_event(view, "annotations_updated", %{}, 20)
    end
  end
end
