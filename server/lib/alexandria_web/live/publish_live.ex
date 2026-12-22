defmodule AlexandriaWeb.PublishLive do
  use AlexandriaWeb, :live_view

  alias Alexandria.{Documents, Publishing}

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns.current_user
    xml_mode = params["mode"] == "xml"
    html_mode = params["mode"] == "html"
    markdown_mode = params["mode"] == "markdown"
    rich_mode = not xml_mode and not html_mode and not markdown_mode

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

    page_title =
      cond do
        html_mode -> "Upload HTML Report"
        markdown_mode -> "Import Markdown"
        xml_mode -> "Import XML"
        true -> "New Document"
      end

    socket =
      socket
      |> assign(:page_title, page_title)
      |> assign(:xml_mode, xml_mode)
      |> assign(:html_mode, html_mode)
      |> assign(:markdown_mode, markdown_mode)
      |> assign(:load_editor, rich_mode)
      |> assign(:editor_config_json, Jason.encode!(editor_config))
      |> assign(:xml, "")
      |> assign(:markdown, "")
      |> assign(:markdown_title, "")
      |> assign(:markdown_validation_result, nil)
      |> assign(:html_title, "")
      |> assign(:html_tags, "")
      |> assign(:html_summary, "")
      |> assign(:visibility, "private")
      |> assign(:slug, "")
      |> assign(:provenance_json, "")
      |> assign(:context_json, "")
      |> assign(:validation_result, nil)
      |> assign(:validation_errors, nil)
      |> allow_upload(:xml_file, accept: ~w(.xml), max_entries: 1, max_file_size: 5_242_880)
      |> allow_upload(:markdown_file, accept: ~w(.md .markdown), max_entries: 1, max_file_size: 5_242_880)
      |> allow_upload(:html_file, accept: ~w(.html .htm), max_entries: 1, max_file_size: 26_214_400)

    layout = if(rich_mode, do: {AlexandriaWeb.Layouts, :editor}, else: {AlexandriaWeb.Layouts, :app})
    {:ok, socket, layout: layout}
  end

  @impl true
  def handle_event("editor_publish_new", %{"xml" => xml}, socket) do
    user = socket.assigns.current_user

    attrs = %{
      "xml" => xml,
      "visibility" => "private",
      "provenance" => %{"harness" => "tiptap-editor"}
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
     |> assign(:markdown, Map.get(params, "markdown", socket.assigns.markdown))
     |> assign(:markdown_title, Map.get(params, "title", socket.assigns.markdown_title))
     |> assign(:html_title, Map.get(params, "title", socket.assigns.html_title))
     |> assign(:html_tags, Map.get(params, "tags", socket.assigns.html_tags))
     |> assign(:html_summary, Map.get(params, "summary", socket.assigns.html_summary))
     |> assign(:visibility, Map.get(params, "visibility", socket.assigns.visibility))
     |> assign(:slug, Map.get(params, "slug", socket.assigns.slug))
     |> assign(:provenance_json, Map.get(params, "provenance_json", socket.assigns.provenance_json))
     |> assign(:context_json, Map.get(params, "context_json", socket.assigns.context_json))}
  end

  @impl true
  def handle_event("publish_html", params, socket) do
    user = socket.assigns.current_user

    uploaded =
      consume_uploaded_entries(socket, :html_file, fn %{path: path}, _entry ->
        {:ok, File.read!(path)}
      end)

    html =
      case uploaded do
        [content | _] when is_binary(content) -> content
        _ -> ""
      end

    attrs = %{
      "html" => html,
      "title" => Map.get(params, "title", socket.assigns.html_title),
      "summary" => Map.get(params, "summary", socket.assigns.html_summary),
      "tags" => Map.get(params, "tags", socket.assigns.html_tags),
      "visibility" => Map.get(params, "visibility", socket.assigns.visibility),
      "slug" => Map.get(params, "slug", socket.assigns.slug),
      "provenance" => Map.get(params, "provenance_json", socket.assigns.provenance_json),
      "context" => Map.get(params, "context_json", socket.assigns.context_json)
    }

    case Publishing.publish_new_html(user, attrs) do
      {:ok, %{document: doc}} ->
        {:noreply,
         socket
         |> put_flash(:info, "Published interactive HTML report.")
         |> push_navigate(to: ~p"/documents/#{Documents.public_id(doc)}")}

      {:error, errors} when is_list(errors) ->
        {:noreply, assign(socket, :validation_errors, errors)}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply, assign(socket, :validation_errors, AlexandriaWeb.API.Presenters.changeset_errors(cs))}

      {:error, reason} ->
        {:noreply,
         assign(socket, :validation_errors, [
           %{code: "publish_failed", message: inspect(reason), path: "/", line: nil}
         ])}
    end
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

  @impl true
  def handle_event("validate_markdown", params, socket) do
    md = resolve_markdown_input(socket, params)
    title = Map.get(params, "title", socket.assigns.markdown_title)

    case Publishing.validate_markdown(md, %{"title" => title}) do
      {:ok, result} ->
        {:noreply,
         socket
         |> assign(:markdown, md)
         |> assign(:markdown_title, title)
         |> assign(:markdown_validation_result, result)
         |> assign(:validation_errors, nil)}

      {:error, errors} ->
        {:noreply,
         socket
         |> assign(:markdown, md)
         |> assign(:markdown_title, title)
         |> assign(:markdown_validation_result, nil)
         |> assign(:validation_errors, errors)}
    end
  end

  @impl true
  def handle_event("publish_markdown", params, socket) do
    user = socket.assigns.current_user
    md = resolve_markdown_input(socket, params)

    attrs = %{
      "kind" => "markdown",
      "markdown" => md,
      "title" => Map.get(params, "title", socket.assigns.markdown_title),
      "visibility" => Map.get(params, "visibility", socket.assigns.visibility),
      "slug" => Map.get(params, "slug", socket.assigns.slug),
      "provenance" => Map.get(params, "provenance_json", socket.assigns.provenance_json),
      "context" => Map.get(params, "context_json", socket.assigns.context_json)
    }

    case Publishing.publish_new_markdown(user, attrs) do
      {:ok, %{document: doc}} ->
        {:noreply,
         socket
         |> put_flash(:info, "Published \"#{doc.title}\" (version 1).")
         |> redirect(to: ~p"/documents/#{Alexandria.Documents.public_id(doc)}")}

      {:error, errors} when is_list(errors) ->
        {:noreply,
         socket
         |> assign(:markdown, md)
         |> assign(:markdown_validation_result, nil)
         |> assign(:validation_errors, errors)}

      {:error, %Ecto.Changeset{} = cs} ->
        {:noreply,
         socket
         |> assign(:markdown, md)
         |> assign(:validation_errors, AlexandriaWeb.API.Presenters.changeset_errors(cs))}

      {:error, {:render_failed, reason}} ->
        {:noreply,
         socket
         |> assign(:markdown, md)
         |> assign(:validation_errors, [
           %{code: "render_failed", message: "Renderer failed: #{inspect(reason)}", path: "/", line: nil}
         ])}

      {:error, reason} ->
        {:noreply,
         socket
         |> assign(:markdown, md)
         |> assign(:validation_errors, [
           %{code: "publish_failed", message: inspect(reason), path: "/", line: nil}
         ])}
    end
  end

  defp resolve_markdown_input(socket, params) do
    uploaded =
      consume_uploaded_entries(socket, :markdown_file, fn %{path: path}, _entry ->
        {:ok, File.read!(path)}
      end)

    case uploaded do
      [content | _] when is_binary(content) -> content
      _ -> Map.get(params, "markdown", socket.assigns.markdown)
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
    cond do
      assigns[:html_mode] -> render_html_upload(assigns)
      assigns[:markdown_mode] -> render_markdown_import(assigns)
      assigns[:xml_mode] -> render_xml_import(assigns)
      true -> render_rich_editor(assigns)
    end
  end

  defp render_markdown_import(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <h1 class="page-title">Import Markdown</h1>
        <p class="page-subtitle">
          Paste or upload GitHub Flavored Markdown / CommonMark (tables, task lists, strikethrough,
          <code>&gt; [!NOTE]</code> alerts, <code>```mermaid</code> diagrams, footnotes, and optional YAML frontmatter).
          Raw HTML is stripped automatically.
        </p>
      </div>
      <a href={~p"/documents/new"} class="btn btn-sm">← Rich editor</a>
    </div>

    <div :if={@markdown_validation_result} class="notice notice-ok">
      <strong>Valid Markdown</strong> — "<%= @markdown_validation_result.ast["title"] %>"
      (<%= length(@markdown_validation_result.ast["sections"]) %> sections,
      <%= @markdown_validation_result.node_count %> nodes,
      SHA-256 <span class="mono"><%= short_hash(@markdown_validation_result.content_sha256) %></span>)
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

    <form phx-change="update_form" phx-submit="publish_markdown">
      <div class="publish-grid">
        <div class="panel">
          <div class="field">
            <label for="md_title_input">Title (optional — overrides frontmatter or first # heading)</label>
            <input id="md_title_input" name="title" type="text" value={@markdown_title} class="input" placeholder="Service Migration Notes" />
          </div>
          <div class="field">
            <label for="markdown_input">GitHub Flavored Markdown source</label>
            <textarea
              id="markdown_input"
              name="markdown"
              class="textarea textarea-mono"
              placeholder={"---\ntags: [architecture, rfc]\n---\n\n# Proposal Title\n\nNarrative with **bold**, ~~strike~~, and [links](https://example.com).\n\n> [!NOTE]\n> GitHub-style alerts render as callouts.\n\n## Details\n\n| Feature | Status |\n| --- | --- |\n| Tables | Supported |"}
            ><%= @markdown %></textarea>
          </div>
          <div class="field">
            <label for="markdown_file_upload">Or upload a .md / .markdown file</label>
            <.live_file_input upload={@uploads.markdown_file} id="markdown_file_upload" />
          </div>
          <div class="button-row" style="margin-top: 0.75rem;">
            <button type="button" phx-click="validate_markdown" phx-value-markdown={@markdown} class="btn">
              Validate Markdown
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
              <label for="md_visibility_select">Visibility</label>
              <select id="md_visibility_select" name="visibility" class="select">
                <option value="private" selected={@visibility == "private"}>Private (owner only)</option>
                <option value="shared" selected={@visibility == "shared"}>Shared (readable by anyone)</option>
              </select>
            </div>
            <div class="field" style="margin-bottom: 0;">
              <label for="md_slug_input">Optional slug</label>
              <input id="md_slug_input" name="slug" type="text" value={@slug} class="input" placeholder="service-migration-notes" />
            </div>
          </div>

          <div class="side-card">
            <h2 class="side-title">Provenance &amp; Context</h2>
            <p style="margin: 0 0 0.75rem; font-size: 0.8rem; color: var(--ink-muted);">
              Optional JSON metadata stored in the version manifest. Treated as untrusted data.
            </p>
            <div class="field">
              <label for="md_provenance_json">Provenance JSON object</label>
              <textarea
                id="md_provenance_json"
                name="provenance_json"
                class="textarea textarea-json"
                placeholder={~s({"agent": "writer", "model": "example"})}
              ><%= @provenance_json %></textarea>
            </div>
            <div class="field" style="margin-bottom: 0;">
              <label for="md_context_json">Context JSON array</label>
              <textarea
                id="md_context_json"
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

  defp render_html_upload(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <h1 class="page-title">Upload HTML Report</h1>
        <p class="page-subtitle">
          Publish a self-contained HTML report (for example <code>quarto render --embed-resources</code> or
          an interactive Plotly/Observable notebook). It runs in an isolated sandbox origin with document-level comments.
        </p>
      </div>
      <a href={~p"/documents/new"} class="btn btn-sm">← Rich editor</a>
    </div>

    <div :if={@validation_errors && @validation_errors != []} class="notice notice-err" role="alert">
      <strong>Upload failed:</strong>
      <ul class="error-list">
        <%= for err <- @validation_errors do %>
          <li>
            <span class="mono"><%= err.code %></span> — <%= err.message %>
          </li>
        <% end %>
      </ul>
    </div>

    <form phx-change="update_form" phx-submit="publish_html">
      <div class="publish-grid">
        <div class="panel">
          <div class="field">
            <label for="html_file_upload">Self-contained HTML file (.html, up to 25 MiB)</label>
            <.live_file_input upload={@uploads.html_file} id="html_file_upload" />
          </div>
          <div class="field">
            <label for="html_title_input">Title (optional — extracted from &lt;title&gt; if blank)</label>
            <input id="html_title_input" name="title" type="text" value={@html_title} class="input" placeholder="Q4 Churn Analysis" />
          </div>
          <div class="field">
            <label for="html_summary_input">Summary (optional)</label>
            <textarea id="html_summary_input" name="summary" rows="3" class="textarea" placeholder="Key takeaways from the report..."><%= @html_summary %></textarea>
          </div>
          <div class="field">
            <label for="html_tags_input">Tags (optional, comma-separated)</label>
            <input id="html_tags_input" name="tags" type="text" value={@html_tags} class="input" placeholder="quarto, data-science, analysis" />
          </div>
          <div class="button-row" style="margin-top: 0.75rem;">
            <button type="submit" class="btn btn-primary">Publish report</button>
          </div>
        </div>

        <div class="sidebar">
          <div class="side-card">
            <h2 class="side-title">Publishing options</h2>
            <div class="field">
              <label for="html_visibility_select">Visibility</label>
              <select id="html_visibility_select" name="visibility" class="select">
                <option value="private" selected={@visibility == "private"}>Private (owner only)</option>
                <option value="shared" selected={@visibility == "shared"}>Shared (readable by anyone)</option>
              </select>
            </div>
            <div class="field" style="margin-bottom: 0;">
              <label for="html_slug_input">Optional slug</label>
              <input id="html_slug_input" name="slug" type="text" value={@slug} class="input" placeholder="q4-churn-analysis" />
            </div>
          </div>

          <div class="side-card">
            <h2 class="side-title">Sandbox isolation</h2>
            <p style="margin: 0; font-size: 0.82rem; color: var(--ink-muted); line-height: 1.5;">
              Interactive HTML reports run inside <code>&lt;iframe sandbox="allow-scripts allow-downloads"&gt;</code>
              on a separate origin with zero cookies and no access to Alexandria APIs or external network hosts.
            </p>
          </div>
        </div>
      </div>
    </form>
    """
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
