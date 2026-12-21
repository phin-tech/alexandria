defmodule AlexandriaWeb.PublishLive do
  use AlexandriaWeb, :live_view

  alias Alexandria.{Documents, Publishing}

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_user
    xml_mode = params["mode"] == "xml"

    starter_ast = %{
      "version" => "1.0",
      "id" => "doc-#{System.unique_integer([:positive])}",
      "lang" => "en",
      "title" => "",
      "subtitle" => nil,
      "meta" => %{"status" => "draft", "tags" => []},
      "sections" => [
        %{
          "type" => "section",
          "id" => "overview",
          "heading" => "Overview",
          "children" => [
            %{"type" => "paragraph", "id" => "p-1", "children" => []}
          ]
        }
      ],
      "references" => []
    }

    editor_config = %{
      docId: "new",
      pubId: "new",
      createMode: true,
      role: "author",
      user: %{
        id: user.id,
        name: user.name || user.email
      },
      version: 0,
      initialAst: starter_ast,
      annotations: [],
      backUrl: ~p"/"
    }

    socket =
      socket
      |> assign(:page_title, if(xml_mode, do: "Import XML", else: "New Document"))
      |> assign(:xml_mode, xml_mode)
      |> assign(:load_editor, not xml_mode)
      |> assign(:editor_config_json, Jason.encode!(editor_config))
      |> assign(:xml, "")
      |> assign(:visibility, "private")
      |> assign(:slug, "")
      |> assign(:provenance_json, "")
      |> assign(:context_json, "")
      |> assign(:validation_result, nil)
      |> assign(:validation_errors, nil)
      |> allow_upload(:xml_file, accept: ~w(.xml), max_entries: 1, max_file_size: 5_242_880)

    layout = if(xml_mode, do: {AlexandriaWeb.Layouts, :app}, else: {AlexandriaWeb.Layouts, :editor})
    {:ok, socket, layout: layout}
  end

  @impl true
  def handle_event("editor_publish_new", %{"xml" => xml}, socket) do
    user = socket.assigns.current_user

    attrs = %{
      "xml" => xml,
      "visibility" => "private",
      "provenance" => %{"source" => "tiptap-editor"}
    }

    case Publishing.publish_new(user, attrs) do
      {:ok, %{document: doc, version: ver}} ->
        pub_id = Documents.public_id(doc)
        {:reply, %{ok: true, version: ver.version, url: ~p"/documents/#{pub_id}"}, socket}

      {:error, errors} when is_list(errors) ->
        msg = Enum.map_join(errors, "; ", & &1.message)
        {:reply, %{ok: false, error: msg}, socket}

      {:error, %Ecto.Changeset{} = cs} ->
        msg =
          AlexandriaWeb.API.Presenters.changeset_errors(cs)
          |> Enum.map_join("; ", & &1.message)

        {:reply, %{ok: false, error: msg}, socket}

      {:error, reason} ->
        {:reply, %{ok: false, error: inspect(reason)}, socket}
    end
  end

  @impl true
  def handle_event("update_form", params, socket) do
    {:noreply,
     socket
     |> assign(:xml, Map.get(params, "xml", socket.assigns.xml))
     |> assign(:visibility, Map.get(params, "visibility", socket.assigns.visibility))
     |> assign(:slug, Map.get(params, "slug", socket.assigns.slug))
     |> assign(:provenance_json, Map.get(params, "provenance_json", socket.assigns.provenance_json))
     |> assign(:context_json, Map.get(params, "context_json", socket.assigns.context_json))}
  end

  @impl true
  def handle_event("validate_xml", params, socket) do
    xml = resolve_xml_input(socket, params)

    case Publishing.validate_xml(xml) do
      {:ok, result} ->
        {:noreply,
         socket
         |> assign(:xml, xml)
         |> assign(:validation_result, result)
         |> assign(:validation_errors, nil)}

      {:error, errors} ->
        {:noreply,
         socket
         |> assign(:xml, xml)
         |> assign(:validation_result, nil)
         |> assign(:validation_errors, errors)}
    end
  end

  @impl true
  def handle_event("publish", params, socket) do
    user = socket.assigns.current_user
    xml = resolve_xml_input(socket, params)
    visibility = Map.get(params, "visibility", socket.assigns.visibility)
    slug = Map.get(params, "slug", socket.assigns.slug)
    provenance_json = Map.get(params, "provenance_json", socket.assigns.provenance_json)
    context_json = Map.get(params, "context_json", socket.assigns.context_json)

    attrs = %{
      "xml" => xml,
      "visibility" => visibility,
      "slug" => slug,
      "provenance" => provenance_json,
      "context" => context_json
    }

    case Publishing.publish_new(user, attrs) do
      {:ok, %{document: doc}} ->
        {:noreply,
         socket
         |> put_flash(:info, "Published \"#{doc.title}\" (version 1).")
         |> redirect(to: ~p"/documents/#{Alexandria.Documents.public_id(doc)}")}

      {:error, errors} when is_list(errors) ->
        {:noreply,
         socket
         |> assign(:xml, xml)
         |> assign(:validation_result, nil)
         |> assign(:validation_errors, errors)}

      {:error, %Ecto.Changeset{} = cs} ->
        errs = AlexandriaWeb.API.Presenters.changeset_errors(cs)

        {:noreply,
         socket
         |> assign(:xml, xml)
         |> assign(:validation_errors, errs)}

      {:error, {:render_failed, reason}} ->
        {:noreply,
         socket
         |> assign(:xml, xml)
         |> assign(:validation_errors, [
           %{code: "render_failed", message: "Renderer failed: #{inspect(reason)}", path: "/", line: nil}
         ])}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:xml, xml)
         |> assign(:validation_errors, [
           %{code: "publish_failed", message: inspect(reason), path: "/", line: nil}
         ])}
    end
  end

  defp resolve_xml_input(socket, params) do
    uploaded =
      consume_uploaded_entries(socket, :xml_file, fn %{path: path}, _entry ->
        {:ok, File.read!(path)}
      end)

    case uploaded do
      [content | _] when is_binary(content) -> content
      _ -> Map.get(params, "xml", socket.assigns.xml)
    end
  end

  @impl true
  def render(assigns) do
    if assigns[:xml_mode] do
      render_xml_import(assigns)
    else
      render_rich_editor(assigns)
    end
  end

  defp render_rich_editor(assigns) do
    ~H"""
    <div id="tiptap-editor-config" data-config={@editor_config_json} hidden></div>
    <div
      id="tiptap-editor-new"
      phx-hook="TipTapEditor"
      phx-update="ignore"
      data-config-id="tiptap-editor-config"
    >
      <div class="ax-editor-loading">Loading editor…</div>
    </div>
    """
  end

  defp render_xml_import(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <h1 class="page-title">Import XML</h1>
        <p class="page-subtitle">
          Paste or upload semantic XML v1.0. Alexandria validates the schema, normalizes the AST,
          and renders an immutable snapshot.
        </p>
      </div>
      <a href={~p"/documents/new"} class="btn btn-sm">← Rich editor</a>
    </div>

    <div :if={@validation_result} class="notice notice-ok">
      <strong>Valid semantic XML v1.0</strong> — "<%= @validation_result.ast["title"] %>"
      (<%= length(@validation_result.ast["sections"]) %> sections,
      <%= @validation_result.node_count %> nodes,
      SHA-256 <span class="mono"><%= short_hash(@validation_result.content_sha256) %></span>)
    </div>

    <div :if={@validation_errors && @validation_errors != []} class="notice notice-err" role="alert">
      <strong>Validation failed:</strong>
      <ul class="error-list">
        <%= for err <- @validation_errors do %>
          <li>
            <span class="mono"><%= err.code %></span>
            <span :if={err.line}> (line <%= err.line %>)</span>
            — <%= err.message %>
            <span :if={err.path} class="mono" style="color: var(--ink-muted);">[<%= err.path %>]</span>
          </li>
        <% end %>
      </ul>
    </div>

    <form phx-change="update_form" phx-submit="publish">
      <div class="publish-grid">
        <div class="panel">
          <div class="field">
            <label for="xml_input">Semantic XML source</label>
            <textarea
              id="xml_input"
              name="xml"
              class="textarea textarea-mono"
              placeholder={~s(<?xml version="1.0" encoding="UTF-8"?>\n<document version="1.0">\n  <title>Proposal Title</title>\n  <section id="overview">\n    <heading>Overview</heading>\n    <paragraph>Narrative content...</paragraph>\n  </section>\n</document>)}
            ><%= @xml %></textarea>
          </div>
          <div class="field">
            <label for="xml_file_upload">Or upload an .xml file</label>
            <.live_file_input upload={@uploads.xml_file} id="xml_file_upload" />
          </div>
          <div class="button-row" style="margin-top: 0.75rem;">
            <button type="button" phx-click="validate_xml" phx-value-xml={@xml} class="btn">
              Validate XML
            </button>
            <button type="submit" class="btn btn-primary">
              Publish snapshot
            </button>
          </div>
        </div>

        <div class="sidebar">
          <div class="side-card">
            <h2 class="side-title">Publishing options</h2>
            <div class="field">
              <label for="visibility_select">Visibility</label>
              <select id="visibility_select" name="visibility" class="select">
                <option value="private" selected={@visibility == "private"}>Private (owner only)</option>
                <option value="shared" selected={@visibility == "shared"}>Shared (readable by anyone)</option>
              </select>
            </div>
            <div class="field" style="margin-bottom: 0;">
              <label for="slug_input">Optional slug</label>
              <input id="slug_input" name="slug" type="text" value={@slug} class="input" placeholder="istio-migration" />
            </div>
          </div>

          <div class="side-card">
            <h2 class="side-title">Provenance &amp; Context</h2>
            <p style="margin: 0 0 0.75rem; font-size: 0.8rem; color: var(--ink-muted);">
              Optional JSON metadata stored in the version manifest. Treated as untrusted data.
            </p>
            <div class="field">
              <label for="provenance_json">Provenance JSON object</label>
              <textarea
                id="provenance_json"
                name="provenance_json"
                class="textarea textarea-json"
                placeholder={~s({"agent": "planner", "model": "example"})}
              ><%= @provenance_json %></textarea>
            </div>
            <div class="field" style="margin-bottom: 0;">
              <label for="context_json">Context JSON array</label>
              <textarea
                id="context_json"
                name="context_json"
                class="textarea textarea-json"
                placeholder={~s([{"label": "Constraint", "kind": "constraint", "content": "..."}])}
              ><%= @context_json %></textarea>
            </div>
          </div>
        </div>
      </div>
    </form>
    """
  end
end
