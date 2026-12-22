defmodule AlexandriaWeb.GlossaryLive do
  @moduledoc """
  Shared global glossary management page (`/glossary`).
  Anyone signed in may browse and propose terms; see `Alexandria.Glossary` for who may
  approve, change and delete them.
  Approved terms automatically highlight with hover tooltips across every document
  where `use_global_glossary` is enabled (without mutating archived snapshots).
  """

  use AlexandriaWeb, :live_view

  alias Alexandria.Glossary

  @forbidden "Only an admin or an editor of the term's source document can do this."

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: Glossary.subscribe()

    {:ok,
     socket
     |> assign(:page_title, "Global Glossary")
     |> assign(:query, "")
     |> assign(:editing_id, nil)
     |> assign(:new_term, "")
     |> assign(:new_definition, "")
     |> load_terms("")}
  end

  @impl true
  def handle_info(:glossary_updated, socket) do
    {:noreply, load_terms(socket, socket.assigns.query)}
  end

  @impl true
  def handle_event("search", %{"q" => q}, socket) do
    {:noreply, socket |> assign(:query, q) |> load_terms(q)}
  end

  @impl true
  def handle_event("create_term", %{"term" => term, "definition" => definition}, socket) do
    user = socket.assigns[:current_user]

    if is_nil(user) do
      {:noreply, put_flash(socket, :error, "Sign in to add global definitions.")}
    else
      case Glossary.upsert_term(user, %{"term" => term, "definition" => definition, "status" => "approved"}) do
        {:ok, t} ->
          {:noreply,
           socket
           |> assign(:new_term, "")
           |> assign(:new_definition, "")
           |> load_terms(socket.assigns.query)
           |> put_flash(
             :info,
             if(t.status == "approved",
               do: "Saved global definition for \"#{t.term}\".",
               else: "Proposed \"#{t.term}\". It goes live once it is approved."
             )
           )}

        {:error, :forbidden} ->
          {:noreply, put_flash(socket, :error, @forbidden)}

        {:error, %Ecto.Changeset{} = cs} ->
          {:noreply, put_flash(socket, :error, format_errors(cs))}
      end
    end
  end

  @impl true
  def handle_event("start_edit", %{"id" => id}, socket) do
    {:noreply, assign(socket, :editing_id, id)}
  end

  @impl true
  def handle_event("cancel_edit", _params, socket) do
    {:noreply, assign(socket, :editing_id, nil)}
  end

  @impl true
  def handle_event("save_edit", %{"term_id" => id, "term" => term, "definition" => definition}, socket) do
    case Glossary.get_term(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Term not found.")}

      existing ->
        case Glossary.update_term(socket.assigns.current_user, existing, %{"term" => term, "definition" => definition}) do
          {:ok, updated} ->
            {:noreply,
             socket
             |> assign(:editing_id, nil)
             |> load_terms(socket.assigns.query)
             |> put_flash(:info, "Updated \"#{updated.term}\".")}

          {:error, :forbidden} ->
            {:noreply, put_flash(socket, :error, @forbidden)}

          {:error, %Ecto.Changeset{} = cs} ->
            {:noreply, put_flash(socket, :error, format_errors(cs))}
        end
    end
  end

  @impl true
  def handle_event("approve_term", %{"id" => id}, socket) do
    case Glossary.get_term(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Term not found.")}

      term ->
        case Glossary.approve_term(socket.assigns.current_user, term) do
          {:ok, updated} ->
            {:noreply,
             socket
             |> load_terms(socket.assigns.query)
             |> put_flash(:info, "Approved \"#{updated.term}\" — it now highlights across all documents.")}

          {:error, :forbidden} ->
            {:noreply, put_flash(socket, :error, @forbidden)}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Could not approve term.")}
        end
    end
  end

  @impl true
  def handle_event("delete_term", %{"id" => id}, socket) do
    case Glossary.get_term(id) do
      nil ->
        {:noreply, put_flash(socket, :error, "Term not found.")}

      term ->
        case Glossary.delete_term(socket.assigns.current_user, term) do
          {:ok, _} ->
            {:noreply,
             socket
             |> load_terms(socket.assigns.query)
             |> put_flash(:info, "Removed \"#{term.term}\" from global glossary.")}

          {:error, :forbidden} ->
            {:noreply, put_flash(socket, :error, @forbidden)}

          {:error, _} ->
            {:noreply, put_flash(socket, :error, "Could not delete term.")}
        end
    end
  end

  defp load_terms(socket, q) do
    terms = Glossary.list_terms(%{"q" => q})
    {proposed, approved} = Enum.split_with(terms, &(&1.status == "proposed"))

    user = socket.assigns.current_user

    socket
    |> assign(:manageable, for(t <- terms, Glossary.can_manage?(user, t), into: MapSet.new(), do: t.id))
    |> assign(:editable, for(t <- terms, Glossary.can_edit?(user, t), into: MapSet.new(), do: t.id))
    |> assign(:proposed_terms, proposed)
    |> assign(:approved_terms, approved)
  end

  defp format_errors(cs) do
    cs
    |> Ecto.Changeset.traverse_errors(fn {msg, opts} ->
      Regex.replace(~r"%{(\w+)}", msg, fn _, key ->
        opts |> Keyword.get(String.to_existing_atom(key), key) |> to_string()
      end)
    end)
    |> Enum.map_join("; ", fn {k, v} -> "#{k} #{Enum.join(v, ", ")}" end)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <h1 class="page-title">Global Glossary</h1>
        <p class="page-subtitle">
          Shared definitions automatically highlight with hover tooltips across every document (local document definitions always take precedence; archived HTML snapshots stay immutable).
        </p>
      </div>
      <div class="button-row">
        <a href={~p"/"} class="btn btn-sm">← Library</a>
      </div>
    </div>

    <div class="side-card" style="margin-bottom: 1.25rem;">
      <h2 class="side-title">Add global definition</h2>
      <form phx-submit="create_term" style="display:grid;gap:0.65rem;">
        <input
          type="text"
          name="term"
          value={@new_term}
          placeholder="Term or acronym (e.g. MCP, ztunnel, AST)"
          class="input"
          required
          minlength="2"
          maxlength="200"
        />
        <textarea
          name="definition"
          rows="2"
          placeholder="Clear, concise plain-English definition…"
          class="input"
          required
          maxlength="4000"
        ><%= @new_definition %></textarea>
        <div>
          <button type="submit" class="btn btn-primary btn-sm">Save global term</button>
        </div>
      </form>
    </div>

    <div :if={@proposed_terms != []} class="side-card" style="margin-bottom: 1.25rem; border-color: var(--warn-border);">
      <h2 class="side-title">Waiting for approval (<%= length(@proposed_terms) %>)</h2>
      <div class="collab-list">
        <div :for={t <- @proposed_terms} class="collab-row" style="align-items:flex-start;gap:1rem;">
          <div style="flex:1;min-width:0;">
            <div style="display:flex;align-items:center;gap:0.5rem;">
              <strong><%= t.term %></strong>
              <span class="badge badge-role badge-role-commenter">proposed</span>
            </div>
            <p style="margin:0.35rem 0 0;font-size:0.88rem;color:var(--ink-secondary);"><%= t.definition %></p>
          </div>
          <div class="collab-actions" style="flex-shrink:0;">
            <button :if={t.id in @manageable} type="button" phx-click="approve_term" phx-value-id={t.id} class="btn btn-primary btn-sm">Approve</button>
            <button :if={t.id in @editable} type="button" phx-click="delete_term" phx-value-id={t.id} class="btn btn-sm">Dismiss</button>
          </div>
        </div>
      </div>
    </div>

    <div class="side-card">
      <div style="display:flex;align-items:center;justify-content:space-between;gap:1rem;margin-bottom:0.85rem;flex-wrap:wrap;">
        <h2 class="side-title" style="margin:0;">Active global terms (<%= length(@approved_terms) %>)</h2>
        <form phx-change="search" phx-submit="search" style="display:flex;gap:0.5rem;">
          <input
            type="search"
            name="q"
            value={@query}
            placeholder="Filter terms…"
            class="input"
            style="width:220px;"
            phx-debounce="150"
          />
        </form>
      </div>

      <%= if @approved_terms == [] do %>
        <p style="margin:0;color:var(--ink-muted);font-size:0.9rem;">
          No global definitions yet. Add one above or click <strong>Make global</strong> on any accepted definition inside a document's Glossary tab.
        </p>
      <% else %>
        <div class="collab-list">
          <div :for={t <- @approved_terms} class="collab-row" style="align-items:flex-start;gap:1rem;padding:0.75rem 0;border-bottom:1px solid var(--rule);">
            <%= if @editing_id == t.id do %>
              <form phx-submit="save_edit" style="flex:1;display:grid;gap:0.5rem;">
                <input type="hidden" name="term_id" value={t.id} />
                <input type="text" name="term" value={t.term} class="input" required minlength="2" maxlength="200" />
                <textarea name="definition" rows="2" class="input" required maxlength="4000"><%= t.definition %></textarea>
                <div class="button-row">
                  <button type="submit" class="btn btn-primary btn-sm">Save</button>
                  <button type="button" phx-click="cancel_edit" class="btn btn-sm">Cancel</button>
                </div>
              </form>
            <% else %>
              <div style="flex:1;min-width:0;">
                <div style="display:flex;align-items:center;gap:0.5rem;flex-wrap:wrap;">
                  <strong><%= t.term %></strong>
                  <span :if={t.source_document} class="mono" style="font-size:0.74rem;color:var(--ink-muted);">
                    from <a href={~p"/documents/#{Alexandria.Documents.public_id(t.source_document)}"}><%= t.source_document.title %></a>
                  </span>
                </div>
                <p style="margin:0.35rem 0 0;font-size:0.88rem;color:var(--ink-secondary);"><%= t.definition %></p>
              </div>
              <div :if={t.id in @manageable} class="collab-actions" style="flex-shrink:0;">
                <button type="button" phx-click="start_edit" phx-value-id={t.id} class="btn btn-sm">Edit</button>
                <button
                  type="button"
                  phx-click="delete_term"
                  phx-value-id={t.id}
                  data-confirm={"Remove \"#{t.term}\" from the global glossary?"}
                  class="btn btn-sm"
                  style="color: var(--err-ink); border-color: var(--err-border);"
                >Delete</button>
              </div>
            <% end %>
          </div>
        </div>
      <% end %>
    </div>
    """
  end
end
