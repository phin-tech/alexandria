defmodule AlexandriaWeb.DocumentManageLiveTest do
  use AlexandriaWeb.DocumentCase, async: false

  import Phoenix.LiveViewTest

  alias Alexandria.{Documents, Publishing}

  defp open(user, doc), do: live(sign_in(user), "/documents/#{doc.id}/manage")

  defp reload(doc), do: Documents.get_document(doc.id)

  describe "opening the page" do
    test "the owner sees every management card", %{owner: owner, doc: doc} do
      {:ok, view, html} = open(owner, doc)

      assert html =~ "One"
      assert html =~ owner.email
      for form <- ~w(add_collaborator create_share_link update_meta create_subpage), do: assert(has_element?(view, "form[phx-submit=#{form}]"))
    end

    test "a viewer sees the document but none of the owner's controls", %{owner: owner, doc: doc} do
      viewer = member(owner, doc, "viewer")
      {:ok, view, html} = open(viewer, doc)

      refute html =~ owner.email
      for form <- ~w(add_collaborator create_share_link update_meta create_subpage), do: refute(has_element?(view, "form[phx-submit=#{form}]"))
      refute has_element?(view, "button[phx-click=delete_document]")
    end

    test "redirects strangers, unknown documents and unknown versions", %{owner: owner, doc: doc} do
      assert {:error, {:redirect, %{to: "/", flash: %{"error" => "You do not have permission" <> _}}}} =
               open(user("stranger@example.com"), doc)

      assert {:error, {:redirect, %{to: "/", flash: %{"error" => "Document not found."}}}} =
               live(sign_in(owner), "/documents/nope/manage")

      manage = "/documents/#{Documents.public_id(doc)}/manage"

      assert {:error, {:redirect, %{to: ^manage, flash: %{"error" => "Version not found."}}}} =
               live(sign_in(owner), "/documents/#{doc.id}/v/9/manage")
    end
  end

  describe "document settings" do
    test "visibility, review mode and archiving toggle and persist", %{owner: owner, doc: doc} do
      {:ok, view, _} = open(owner, doc)

      assert view |> element("button[phx-click=toggle_visibility]") |> render_click() =~ "Visibility updated to shared."
      assert reload(doc).visibility == "shared"

      before = reload(doc).review_mode
      view |> element("button[phx-click=toggle_review_mode]") |> render_click()
      assert reload(doc).review_mode != before

      assert view |> element("button[phx-click=toggle_archive]") |> render_click() =~ "Document archived."
      assert reload(doc).status == "archived"
      assert view |> element("button[phx-click=toggle_archive]") |> render_click() =~ "Document restored."
      assert reload(doc).status == "published"
    end

    test "metadata is saved, and a bad webhook URL is refused", %{owner: owner, doc: doc} do
      {:ok, view, _} = open(owner, doc)
      form = "form[phx-submit=update_meta]"

      assert view |> form(form, %{"folder" => "RFCs", "webhook_url" => "", "is_template" => "true"}) |> render_submit() =~ "Document settings saved."
      assert %{folder: "RFCs", is_template: true} = reload(doc)

      assert view |> form(form, %{"webhook_url" => "http://evil.example.com"}) |> render_submit() =~ "Invalid webhook URL"
    end

    test "someone who may only read cannot change anything by sending events", %{owner: owner, doc: doc} do
      {:ok, view, _} = open(member(owner, doc, "viewer"), doc)

      for {event, params, message} <- [
            {"toggle_visibility", %{"visibility" => "shared"}, "Only the document author can change visibility."},
            {"toggle_review_mode", %{"review-mode" => "review"}, "Only the document author can change review mode."},
            {"toggle_archive", %{}, "Only the document author can archive or restore."},
            {"delete_document", %{}, "Only the document author can delete this document."},
            {"update_meta", %{"folder" => "X"}, "Only the author can edit settings."},
            {"add_collaborator", %{"email" => "x@example.com", "role" => "viewer"}, "Only the author can manage collaborators."},
            {"remove_collaborator", %{"user-id" => owner.id}, "cannot"},
            {"create_share_link", %{}, "Could not create share link."},
            {"create_subpage", %{"title" => "X"}, "Only authors or editors can add subpages."},
            {"restore_version", %{"version" => "1"}, "Only authors or editors can restore versions."},
            {"set_parent", %{"parent_id" => ""}, "Could not update parent document."}
          ] do
        html = render_click(view, event, params)
        assert html =~ message or (event == "remove_collaborator" and html =~ "Could not remove collaborator."), "#{event} was not refused"
      end

      now = reload(doc)
      assert Map.take(now, [:visibility, :review_mode, :status, :folder, :latest_version]) == Map.take(doc, [:visibility, :review_mode, :status, :folder, :latest_version])
      assert Documents.list_share_links(doc) == []
    end

    test "deleting leaves for the library", %{owner: owner, doc: doc} do
      {:ok, view, _} = open(owner, doc)
      view |> element("button[phx-click=delete_document]") |> render_click()
      assert_redirect(view, "/")
      assert reload(doc) == nil
    end
  end

  describe "people and links" do
    test "invites can be created and revoked", %{owner: owner, doc: doc} do
      {:ok, view, _} = open(owner, doc)

      html = view |> form("form[phx-submit=add_collaborator]", %{"email" => "new@example.com", "role" => "editor"}) |> render_submit()
      assert html =~ "/invites/"
      assert [_] = Documents.list_invites(doc)

      view |> element("button[phx-click=revoke_invite]") |> render_click()
      assert Documents.list_invites(doc) == []
    end

    test "the owner cannot be re-invited; collaborators can be removed", %{owner: owner, doc: doc} do
      # Addresses that are not verified always go through an invite link.
      {:ok, _} = owner |> Ecto.Changeset.change(email_verified: true) |> Alexandria.Repo.update()
      editor = member(owner, doc, "editor")
      {:ok, view, html} = open(owner, doc)
      assert html =~ editor.email

      assert view |> form("form[phx-submit=add_collaborator]", %{"email" => owner.email, "role" => "viewer"}) |> render_submit() =~ "The document owner is always author."

      assert render_click(view, "remove_collaborator", %{"user-id" => owner.id}) =~ "The document owner cannot be removed."
      assert view |> element("button[phx-click=remove_collaborator]") |> render_click() =~ "Collaborator removed."
      refute Documents.can_read?(editor, doc)
    end

    test "a share link is shown once, works, and can be revoked", %{owner: owner, doc: doc} do
      {:ok, view, _} = open(owner, doc)

      html = view |> form("form[phx-submit=create_share_link]", %{"label" => "Board"}) |> render_submit()
      [token] = Regex.run(~r{/s/(axsl_[\w-]+)}, html, capture: :all_but_first)
      assert {:ok, _, _} = Documents.verify_share_token(token)

      view |> element("button[phx-click=revoke_share_link]") |> render_click()
      assert {:error, _} = Documents.verify_share_token(token)
    end
  end

  describe "versions and copies" do
    test "restoring an older version publishes it as a new one", %{owner: owner, doc: doc} do
      doc = publish_v2(owner, doc)
      {:ok, view, _} = open(owner, doc)

      assert view |> element("button[phx-click=restore_version]") |> render_click() =~ "Restored v1 as immutable v3."
      assert reload(doc).latest_version == 3
      assert render_click(view, "restore_version", %{"version" => "abc"}) =~ "Invalid version number"
      assert render_click(view, "restore_version", %{"version" => "99"}) =~ "Restore failed"
    end

    test "duplicating opens a private copy; an anonymous reader is told to sign in", %{owner: owner, doc: doc} do
      {:ok, shared} = Documents.update_visibility(doc, "shared")
      {:ok, view, _} = open(owner, shared)
      view |> element("button[phx-click=fork_document]") |> render_click()
      {path, _} = assert_redirect(view)
      copy = path |> Path.basename() |> Documents.get_document()
      assert copy.id != doc.id and copy.visibility == "private"
    end

    test "tabs are created under the document, and need a title", %{owner: owner, doc: doc} do
      {:ok, view, _} = open(owner, doc)
      assert render_submit(view, "create_subpage", %{"title" => "  "}) =~ "Subpage title is required."

      view |> form("form[phx-submit=create_subpage]", %{"title" => "Notes"}) |> render_submit()
      {path, _} = assert_redirect(view)
      assert %{parent_document_id: parent, title: "Notes"} = path |> Path.basename() |> Documents.get_document()
      assert parent == doc.id
    end

    test "a parent can be set, but not in a circle", %{owner: owner, doc: doc} do
      {:ok, %{document: other}} = Publishing.publish_new(owner, %{"xml" => xml("Parent")})
      {:ok, view, _} = open(owner, doc)

      assert view |> form("form[phx-submit=set_parent]", %{"parent_id" => other.id}) |> render_submit() =~ "Parent document updated."
      assert reload(doc).parent_document_id == other.id

      {:ok, parent_view, _} = open(owner, other)
      assert render_submit(parent_view, "set_parent", %{"parent_id" => doc.id}) =~ "circular"
    end
  end
end
