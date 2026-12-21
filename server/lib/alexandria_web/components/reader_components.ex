defmodule AlexandriaWeb.ReaderComponents do
  @moduledoc """
  Controlled HEEx components for interactive LiveView Reader Mode.

  Renders normalized Document AST v1.0 directly with Phoenix auto-escaping
  (zero `raw/1`), sanitized URLs/assets, Mermaid diagrams served as isolated
  `<img>` SVGs, glossary/accepted-definition hover tooltips (matching both
  `<term>` tags and plain narrative strings), and Notion/Google Docs-style
  inline margin annotation bubbles with reply & review controls.
  """

  use Phoenix.Component

  alias Alexandria.Documents.Annotation

  # ---------------------------------------------------------------------------
  # Glossary Index (AST <definition> blocks + accepted/revised definition anns)
  # ---------------------------------------------------------------------------

  def build_glossary(ast, annotations) do
    ast_defs =
      ast
      |> Map.get("sections", [])
      |> collect_ast_definitions()

    by_id =
      Enum.reduce(ast_defs, %{}, fn entry, acc ->
        Map.put(acc, entry.key, entry)
      end)

    by_term =
      Enum.reduce(ast_defs, %{}, fn entry, acc ->
        Map.put_new(acc, String.downcase(entry.term), entry)
      end)

    by_term =
      annotations
      |> List.wrap()
      |> Enum.filter(fn a ->
        is_nil(a.parent_id) and a.kind == "definition" and a.status in ["accepted", "revised"]
      end)
      |> Enum.reduce(by_term, fn ann, acc ->
        term = (ann.resolution_term || ann.term || "") |> String.trim()
        meaning = (ann.resolution_body || ann.body || "") |> normalize_ws()

        if String.length(term) >= 2 and meaning != "" do
          entry = %{
            key: "ann-#{ann.id}",
            term: term,
            meaning: meaning,
            href: nil,
            source: :accepted,
            node_id: ann.node_id
          }

          Map.put_new(acc, String.downcase(term), entry)
        else
          acc
        end
      end)

    entries =
      by_term
      |> Map.values()
      |> Enum.sort_by(&(-String.length(&1.term)))

    pattern =
      case entries do
        [] ->
          nil

        list ->
          alts = Enum.map_join(list, "|", &Regex.escape(&1.term))

          case Regex.compile("(?<![A-Za-z0-9_-])(#{alts})(?![A-Za-z0-9_-])", "iu") do
            {:ok, re} -> re
            _ -> nil
          end
      end

    %{by_id: by_id, by_term: by_term, entries: entries, pattern: pattern}
  end

  defp collect_ast_definitions(blocks) when is_list(blocks) do
    Enum.flat_map(blocks, fn
      %{"type" => "section", "children" => ch} ->
        collect_ast_definitions(ch)

      %{"type" => "definition", "id" => id, "term" => term, "meaning" => meaning} ->
        t = String.trim(term || "")
        m = flatten_inline(meaning || [])

        if String.length(t) >= 2 and m != "" do
          [%{key: id, term: t, meaning: m, href: "##{URI.encode(id)}", source: :glossary, node_id: id}]
        else
          []
        end

      _ ->
        []
    end)
  end

  defp collect_ast_definitions(_), do: []

  defp flatten_inline(nodes) when is_list(nodes) do
    nodes
    |> Enum.map(fn
      %{"text" => t} when is_binary(t) -> t
      %{"children" => ch} when is_list(ch) -> flatten_inline(ch)
      _ -> ""
    end)
    |> Enum.join("")
    |> normalize_ws()
  end

  defp flatten_inline(_), do: ""

  defp normalize_ws(str), do: str |> String.replace(~r/\s+/, " ") |> String.trim()

  defp lookup_term(glossary, text, ref) do
    cond do
      is_binary(ref) and Map.has_key?(glossary.by_id, ref) ->
        Map.get(glossary.by_id, ref)

      true ->
        Map.get(glossary.by_term, String.downcase(String.trim(text || "")))
    end
  end

  defp split_text(text, %{pattern: nil}), do: [{:text, text}]

  defp split_text(text, %{pattern: re, by_term: by_term}) when is_binary(text) do
    if String.length(text) < 2 do
      [{:text, text}]
    else
      parts = Regex.split(re, text, include_captures: true)

      Enum.map(parts, fn part ->
        case Map.get(by_term, String.downcase(part)) do
          nil -> {:text, part}
          entry -> {:match, part, entry}
        end
      end)
      |> Enum.reject(fn
        {:text, ""} -> true
        _ -> false
      end)
    end
  end

  # ---------------------------------------------------------------------------
  # Safe URL & Asset Helpers
  # ---------------------------------------------------------------------------

  def safe_href(nil), do: nil

  def safe_href(url) when is_binary(url) do
    trimmed = String.trim(url)

    cond do
      trimmed == "" -> nil
      String.match?(trimmed, ~r/[\x00-\x1f\x7f]/) -> nil
      String.starts_with?(trimmed, "#") -> trimmed
      String.match?(trimmed, ~r/^https?:\/\/[^\s\\]+$/i) -> trimmed
      String.match?(trimmed, ~r/^mailto:[^\s\\]+$/i) -> trimmed
      true -> nil
    end
  end

  def safe_asset_src(nil, _base), do: nil

  def safe_asset_src(src, base) when is_binary(src) do
    cond do
      src == "" -> nil
      String.match?(src, ~r/[\x00-\x1f\x7f\s\\:?#%]/) -> nil
      String.starts_with?(src, "/") or String.ends_with?(src, "/") -> nil
      src |> String.split("/") |> Enum.any?(&(&1 in ["", ".", ".."])) -> nil
      true -> String.trim_trailing(base, "/") <> "/" <> src
    end
  end

  # ---------------------------------------------------------------------------
  # Document Root
  # ---------------------------------------------------------------------------

  attr :ast, :map, required: true
  attr :manifest, :map, default: nil
  attr :pub_id, :string, required: true
  attr :doc_id, :string, required: true
  attr :version_num, :integer, required: true
  attr :glossary, :map, required: true
  attr :threads_by_node, :map, required: true
  attr :active_node, :string, default: nil
  attr :composer_node, :string, default: nil
  attr :composer_kind, :string, default: "comment"
  attr :composer_quote, :string, default: nil
  attr :revising_id, :string, default: nil
  attr :replying_id, :string, default: nil
  attr :can_comment, :boolean, default: false
  attr :can_edit, :boolean, default: false
  attr :current_user, :any, default: nil
  attr :orphan_threads, :list, default: []

  def reader_document(assigns) do
    meta = Map.get(assigns.ast, "meta") || %{}
    authors = Map.get(meta, "authors") || []
    tags = Map.get(meta, "tags") || []
    references = Map.get(assigns.ast, "references") || []
    sections = Map.get(assigns.ast, "sections") || []

    assigns =
      assigns
      |> assign(:meta, meta)
      |> assign(:authors, authors)
      |> assign(:tags, tags)
      |> assign(:references, references)
      |> assign(:sections, sections)
      |> assign(:asset_base, "/api/v1/documents/#{assigns.doc_id}/versions/#{assigns.version_num}/assets/")

    ~H"""
    <article class="r-document" id={@ast["id"]} data-node-id={@ast["id"]}>
      <header class="r-header">
        <div class="r-eyebrow">
          <span :if={@meta["status"]} class="r-status-badge"><%= @meta["status"] %></span>
          <span class="r-id-chip"><%= @pub_id %></span>
        </div>
        <h1 class="r-title"><%= @ast["title"] %></h1>
        <p :if={@ast["subtitle"]} class="r-subtitle"><%= @ast["subtitle"] %></p>
        <div :if={@ast["summary"] && @ast["summary"] != []} class="r-summary">
          <p><.inline_nodes nodes={@ast["summary"]} glossary={@glossary} /></p>
        </div>
        <div :if={@authors != [] || @tags != [] || @meta["created"]} class="r-meta">
          <span :if={@authors != []} class="r-meta-group">
            <span class="r-meta-label">By</span> <%= Enum.join(@authors, ", ") %>
          </span>
          <span :if={@meta["created"]} class="r-meta-group">
            <span class="r-meta-label">Created</span> <%= @meta["created"] %>
          </span>
          <span :if={@tags != []} class="r-meta-group">
            <span :for={t <- @tags} class="r-tag-chip"><%= t %></span>
          </span>
        </div>
      </header>

      <nav :if={@sections != []} class="r-toc" aria-label="Table of contents">
        <div class="r-toc-title">Contents</div>
        <.toc_list sections={@sections} />
        <ul :if={@references != []} class="r-toc-list">
          <li><a class="r-toc-link" href="#references">References</a></li>
        </ul>
      </nav>

      <main class="r-body">
        <.section_node
          :for={sec <- @sections}
          section={sec}
          depth={2}
          pub_id={@pub_id}
          version_num={@version_num}
          asset_base={@asset_base}
          glossary={@glossary}
          threads_by_node={@threads_by_node}
          active_node={@active_node}
          composer_node={@composer_node}
          composer_kind={@composer_kind}
          composer_quote={@composer_quote}
          revising_id={@revising_id}
          replying_id={@replying_id}
          can_comment={@can_comment}
          can_edit={@can_edit}
          current_user={@current_user}
        />

        <section :if={@references != []} class="r-references" id="references">
          <h2 class="r-heading">References</h2>
          <ol class="r-references-list">
            <li :for={ref <- @references} id={"ref-#{ref["id"]}"} class="r-reference-item">
              <div class="r-reference-entry">
                <%= if url = safe_href(ref["url"]) do %>
                  <a href={url} class="r-reference-title" target="_blank" rel="noopener noreferrer">
                    <%= ref["title"] %>
                  </a>
                <% else %>
                  <span class="r-reference-title"><%= ref["title"] %></span>
                <% end %>
                <span :if={ref["authors"]} class="r-reference-authors">. <%= ref["authors"] %></span>
                <span :if={ref["year"]} class="r-reference-year"> (<%= ref["year"] %>)</span>
              </div>
              <div :if={ref["note"]} class="r-reference-note"><%= ref["note"] %></div>
            </li>
          </ol>
        </section>

        <section :if={@orphan_threads != []} class="r-orphans" id="annotations">
          <h2 class="r-heading">Other Annotations</h2>
          <.thread_card
            :for={thread <- @orphan_threads}
            thread={thread}
            revising_id={@revising_id}
            replying_id={@replying_id}
            can_comment={@can_comment}
            can_edit={@can_edit}
            current_user={@current_user}
          />
        </section>
      </main>
    </article>
    """
  end

  attr :sections, :list, required: true

  defp toc_list(assigns) do
    ~H"""
    <ul class="r-toc-list">
      <li :for={sec <- @sections}>
        <a class="r-toc-link" href={"##{sec["id"]}"}><%= sec["heading"] %></a>
        <% subs = Enum.filter(sec["children"] || [], &(&1["type"] == "section")) %>
        <.toc_list :if={subs != []} sections={subs} />
      </li>
    </ul>
    """
  end

  # ---------------------------------------------------------------------------
  # Sections & Blocks with Margin Bubble Wrapper
  # ---------------------------------------------------------------------------

  attr :section, :map, required: true
  attr :depth, :integer, default: 2
  attr :pub_id, :string, required: true
  attr :version_num, :integer, required: true
  attr :asset_base, :string, required: true
  attr :glossary, :map, required: true
  attr :threads_by_node, :map, required: true
  attr :active_node, :string, default: nil
  attr :composer_node, :string, default: nil
  attr :composer_kind, :string, default: "comment"
  attr :composer_quote, :string, default: nil
  attr :revising_id, :string, default: nil
  attr :replying_id, :string, default: nil
  attr :can_comment, :boolean, default: false
  attr :can_edit, :boolean, default: false
  attr :current_user, :any, default: nil

  def section_node(assigns) do
    level = min(6, max(2, assigns.depth))
    assigns = assign(assigns, :level, level)

    ~H"""
    <section class={"r-section r-depth-#{@level}"} id={@section["id"]} data-node-id={@section["id"]}>
      <.margin_wrapper
        node_id={@section["id"]}
        threads={Map.get(@threads_by_node, @section["id"], [])}
        active_node={@active_node}
        composer_node={@composer_node}
        composer_kind={@composer_kind}
        composer_quote={@composer_quote}
        revising_id={@revising_id}
        replying_id={@replying_id}
        can_comment={@can_comment}
        can_edit={@can_edit}
        current_user={@current_user}
      >
        <.dynamic_heading level={@level} id={@section["id"]} text={@section["heading"]} />
      </.margin_wrapper>

      <%= for child <- @section["children"] || [] do %>
        <%= if child["type"] == "section" do %>
          <.section_node
            section={child}
            depth={@level + 1}
            pub_id={@pub_id}
            version_num={@version_num}
            asset_base={@asset_base}
            glossary={@glossary}
            threads_by_node={@threads_by_node}
            active_node={@active_node}
            composer_node={@composer_node}
            composer_kind={@composer_kind}
            composer_quote={@composer_quote}
            revising_id={@revising_id}
            replying_id={@replying_id}
            can_comment={@can_comment}
            can_edit={@can_edit}
            current_user={@current_user}
          />
        <% else %>
          <.margin_wrapper
            node_id={child["id"]}
            threads={Map.get(@threads_by_node, child["id"], [])}
            active_node={@active_node}
            composer_node={@composer_node}
            composer_kind={@composer_kind}
            composer_quote={@composer_quote}
            revising_id={@revising_id}
            replying_id={@replying_id}
            can_comment={@can_comment}
            can_edit={@can_edit}
            current_user={@current_user}
          >
            <.block_node
              block={child}
              pub_id={@pub_id}
              version_num={@version_num}
              asset_base={@asset_base}
              glossary={@glossary}
              threads={Map.get(@threads_by_node, child["id"], [])}
              can_comment={@can_comment}
            />
          </.margin_wrapper>
        <% end %>
      <% end %>
    </section>
    """
  end

  attr :level, :integer, required: true
  attr :id, :string, required: true
  attr :text, :string, required: true

  defp dynamic_heading(assigns) do
    ~H"""
    <%= case @level do %>
      <% 2 -> %><h2 class="r-heading"><%= @text %><a class="r-anchor" href={"##{@id}"} aria-label="Link to section">#</a></h2>
      <% 3 -> %><h3 class="r-heading"><%= @text %><a class="r-anchor" href={"##{@id}"} aria-label="Link to section">#</a></h3>
      <% 4 -> %><h4 class="r-heading"><%= @text %><a class="r-anchor" href={"##{@id}"} aria-label="Link to section">#</a></h4>
      <% 5 -> %><h5 class="r-heading"><%= @text %><a class="r-anchor" href={"##{@id}"} aria-label="Link to section">#</a></h5>
      <% _ -> %><h6 class="r-heading"><%= @text %><a class="r-anchor" href={"##{@id}"} aria-label="Link to section">#</a></h6>
    <% end %>
    """
  end

  attr :node_id, :string, required: true
  attr :threads, :list, default: []
  attr :active_node, :string, default: nil
  attr :composer_node, :string, default: nil
  attr :composer_kind, :string, default: "comment"
  attr :composer_quote, :string, default: nil
  attr :revising_id, :string, default: nil
  attr :replying_id, :string, default: nil
  attr :can_comment, :boolean, default: false
  attr :can_edit, :boolean, default: false
  attr :current_user, :any, default: nil
  slot :inner_block, required: true

  defp margin_wrapper(assigns) do
    count = length(assigns.threads)
    has_open = Enum.any?(assigns.threads, fn t -> t.root.status == "open" end)
    is_open = assigns.active_node == assigns.node_id or assigns.composer_node == assigns.node_id
    show_composer = assigns.composer_node == assigns.node_id and assigns.can_comment

    assigns =
      assigns
      |> assign(:count, count)
      |> assign(:has_open, has_open)
      |> assign(:is_open, is_open)
      |> assign(:show_composer, show_composer)

    ~H"""
    <div class={"r-node #{if @is_open, do: "r-node-active"} #{if @count > 0, do: "r-node-annotated"}"}>
      <div class="r-node-content">
        <%= render_slot(@inner_block) %>
      </div>

      <div class="r-margin-rail">
        <div class="r-margin-triggers">
          <button
            :if={@count > 0}
            type="button"
            phx-click="toggle_node"
            phx-value-node-id={@node_id}
            class={"r-bubble #{if @has_open, do: "r-bubble-open", else: "r-bubble-resolved"}"}
            title={"#{@count} #{if @count == 1, do: "annotation", else: "annotations"}"}
          >
            <svg viewBox="0 0 16 16" width="13" height="13" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
              <path d="M2.5 3.5h11a1 1 0 0 1 1 1v6a1 1 0 0 1-1 1H7l-3 2.5v-2.5H2.5a1 1 0 0 1-1-1v-6a1 1 0 0 1 1-1Z" />
            </svg>
            <span><%= @count %></span>
          </button>

          <button
            :if={@can_comment}
            type="button"
            phx-click="open_composer"
            phx-value-node-id={@node_id}
            class="r-add-bubble"
            title="Add comment or proposal"
            aria-label="Add comment or proposal"
          >
            +
          </button>
        </div>

        <div :if={@is_open} class="r-popover" role="dialog" aria-label="Inline annotations">
          <div class="r-popover-head">
            <span class="r-popover-node mono"><%= @node_id %></span>
            <button type="button" phx-click="close_popover" class="r-popover-close" aria-label="Close">×</button>
          </div>

          <.thread_card
            :for={thread <- @threads}
            thread={thread}
            revising_id={@revising_id}
            replying_id={@replying_id}
            can_comment={@can_comment}
            can_edit={@can_edit}
            current_user={@current_user}
          />

          <div :if={@can_comment and not @show_composer} class="r-popover-actions">
            <button type="button" phx-click="open_composer" phx-value-node-id={@node_id} class="r-link-btn">
              + New comment or proposal
            </button>
          </div>

          <form :if={@show_composer} phx-submit="create_annotation" class="r-composer">
            <input type="hidden" name="node_id" value={@node_id} />
            <input :if={@composer_quote} type="hidden" name="anchor_quote" value={@composer_quote} />
            <blockquote :if={@composer_quote} class="r-thread-quote">
              <%= @composer_quote %>
            </blockquote>
            <div class="r-composer-row">
              <select name="kind" phx-change="change_composer_kind" class="r-input r-input-sm">
                <option value="comment" selected={@composer_kind == "comment"}>Comment</option>
                <option value="definition" selected={@composer_kind == "definition"}>Definition</option>
                <option value="footnote" selected={@composer_kind == "footnote"}>Footnote</option>
                <option value="revision" selected={@composer_kind == "revision"}>Revision</option>
              </select>
            </div>
            <input
              :if={@composer_kind == "definition"}
              type="text"
              name="term"
              placeholder="Term (e.g. HBONE)"
              class="r-input r-input-sm"
              required
            />
            <input
              :if={@composer_kind in ["footnote", "revision"]}
              type="text"
              name="title"
              placeholder="Optional title"
              class="r-input r-input-sm"
            />
            <textarea
              name="body"
              rows="3"
              placeholder="Write a comment or proposed explanation..."
              class="r-input r-input-sm"
              required
            ></textarea>
            <div class="r-composer-btns">
              <button type="submit" class="btn btn-primary btn-sm">Post</button>
              <button type="button" phx-click="close_composer" class="btn btn-sm">Cancel</button>
            </div>
          </form>
        </div>
      </div>
    </div>
    """
  end

  attr :thread, :map, required: true
  attr :revising_id, :string, default: nil
  attr :replying_id, :string, default: nil
  attr :can_comment, :boolean, default: false
  attr :can_edit, :boolean, default: false
  attr :current_user, :any, default: nil

  defp thread_card(assigns) do
    root = assigns.thread.root
    can_delete = assigns.can_edit or (assigns.current_user && root.author_id == assigns.current_user.id)
    is_revising = assigns.revising_id == root.id
    is_replying = assigns.replying_id == root.id

    assigns =
      assigns
      |> assign(:root, root)
      |> assign(:replies, assigns.thread.replies)
      |> assign(:can_delete, can_delete)
      |> assign(:is_revising, is_revising)
      |> assign(:is_replying, is_replying)

    ~H"""
    <div class={"r-thread r-thread-#{@root.status}"}>
      <div class="r-thread-meta">
        <span class={"r-ann-kind r-ann-kind-#{@root.kind}"}><%= @root.kind %></span>
        <span class={"r-ann-status r-ann-status-#{@root.status}"}><%= @root.status %></span>
        <span :if={@root.incorporated_version} class="r-ann-inc">in v<%= @root.incorporated_version %></span>
        <span :if={@root.origin && @root.origin["agent"]} class="r-ann-origin"><%= @root.origin["agent"] %></span>
      </div>

      <blockquote :if={@root.anchor_quote} class="r-thread-quote"><%= @root.anchor_quote %></blockquote>
      <div :if={@root.resolution_term || @root.term} class="r-thread-heading">
        <%= @root.resolution_term || @root.term %>
      </div>
      <div :if={@root.resolution_title || @root.title} class="r-thread-heading">
        <%= @root.resolution_title || @root.title %>
      </div>
      <p class="r-thread-body"><%= @root.resolution_body || @root.body %></p>
      <div :if={@root.reviewer_note} class="r-reviewer-note">
        <strong>Review:</strong> <%= @root.reviewer_note %>
      </div>
      <div class="r-thread-author">
        <%= party_label(@root.author) %>
      </div>

      <div :if={@replies != []} class="r-replies">
        <div :for={rep <- @replies} class="r-reply">
          <div class="r-reply-head">
            <span class="r-reply-author"><%= party_label(rep.author) %></span>
            <span :if={rep.origin && rep.origin["agent"]} class="r-ann-origin"><%= rep.origin["agent"] %></span>
            <button
              :if={@can_edit or (@current_user && rep.author_id == @current_user.id)}
              type="button"
              phx-click="delete_annotation"
              phx-value-id={rep.id}
              class="r-reply-del"
              title="Delete reply"
            >×</button>
          </div>
          <p class="r-reply-body"><%= rep.body %></p>
        </div>
      </div>

      <div class="r-thread-actions">
        <%= if @can_edit and @root.status == "open" and not @is_revising do %>
          <button type="button" phx-click="review_annotation" phx-value-id={@root.id} phx-value-status="accepted" class="r-act r-act-accept">Accept</button>
          <button type="button" phx-click="open_revise" phx-value-id={@root.id} class="r-act">Revise</button>
          <button type="button" phx-click="review_annotation" phx-value-id={@root.id} phx-value-status="rejected" class="r-act r-act-reject">Reject</button>
        <% end %>
        <button :if={@can_comment and not @is_replying} type="button" phx-click="open_reply" phx-value-id={@root.id} class="r-act">Reply</button>
        <button :if={@can_delete} type="button" phx-click="delete_annotation" phx-value-id={@root.id} class="r-act r-act-reject">Delete</button>
      </div>

      <form :if={@is_revising and @can_edit} phx-submit="submit_revise" class="r-inline-form">
        <input type="hidden" name="annotation_id" value={@root.id} />
        <input :if={@root.kind == "definition"} type="text" name="resolution_term" value={@root.resolution_term || @root.term} placeholder="Revised term" class="r-input r-input-sm" />
        <input :if={@root.kind in ["footnote", "revision"]} type="text" name="resolution_title" value={@root.resolution_title || @root.title} placeholder="Revised title" class="r-input r-input-sm" />
        <textarea name="resolution_body" rows="3" class="r-input r-input-sm" required><%= @root.resolution_body || @root.body %></textarea>
        <input type="text" name="reviewer_note" placeholder="Review note (optional)" class="r-input r-input-sm" />
        <div class="r-composer-btns">
          <button type="submit" class="btn btn-primary btn-sm">Save revised</button>
          <button type="button" phx-click="cancel_inline" class="btn btn-sm">Cancel</button>
        </div>
      </form>

      <form :if={@is_replying and @can_comment} phx-submit="submit_reply" class="r-inline-form">
        <input type="hidden" name="parent_id" value={@root.id} />
        <input type="hidden" name="node_id" value={@root.node_id} />
        <textarea name="body" rows="2" placeholder="Write a reply..." class="r-input r-input-sm" required></textarea>
        <div class="r-composer-btns">
          <button type="submit" class="btn btn-primary btn-sm">Reply</button>
          <button type="button" phx-click="cancel_inline" class="btn btn-sm">Cancel</button>
        </div>
      </form>
    </div>
    """
  end

  defp party_label(%{name: n}) when is_binary(n) and n != "", do: n
  defp party_label(%{email: e}) when is_binary(e) and e != "", do: e
  defp party_label(_), do: "Unknown"

  # ---------------------------------------------------------------------------
  # Block Renderers
  # ---------------------------------------------------------------------------

  attr :block, :map, required: true
  attr :pub_id, :string, required: true
  attr :version_num, :integer, required: true
  attr :asset_base, :string, required: true
  attr :glossary, :map, required: true
  attr :threads, :list, default: []
  attr :can_comment, :boolean, default: false

  def block_node(%{block: %{"type" => "paragraph"}} = assigns) do
    highlights = extract_quote_highlights(assigns.threads, assigns.block["id"])
    assigns = assign(assigns, :highlights, highlights)

    ~H"""
    <p class="r-paragraph" id={@block["id"]} data-node-id={@block["id"]}>
      <.inline_nodes nodes={@block["children"] || []} glossary={@glossary} highlights={@highlights} />
    </p>
    """
  end

  def block_node(%{block: %{"type" => "list"}} = assigns) do
    highlights = extract_quote_highlights(assigns.threads, assigns.block["id"])
    assigns = assign(assigns, :highlights, highlights)

    ~H"""
    <%= if @block["ordered"] do %>
      <ol class="r-list" id={@block["id"]} data-node-id={@block["id"]}>
        <li :for={item <- @block["items"] || []}><.inline_nodes nodes={item} glossary={@glossary} highlights={@highlights} /></li>
      </ol>
    <% else %>
      <ul class="r-list" id={@block["id"]} data-node-id={@block["id"]}>
        <li :for={item <- @block["items"] || []}><.inline_nodes nodes={item} glossary={@glossary} highlights={@highlights} /></li>
      </ul>
    <% end %>
    """
  end

  def block_node(%{block: %{"type" => "comparison"}} = assigns) do
    highlights = extract_quote_highlights(assigns.threads, assigns.block["id"])
    assigns = assign(assigns, :highlights, highlights)

    ~H"""
    <div class="r-comparison" id={@block["id"]} data-node-id={@block["id"]}>
      <div :if={@block["label"]} class="r-comparison-label"><%= @block["label"] %></div>
      <div class="r-comparison-grid">
        <div class="r-comparison-card r-comparison-plain">
          <div class="r-comparison-head">Plain English</div>
          <p><.inline_nodes nodes={@block["plain"] || []} glossary={@glossary} highlights={@highlights} /></p>
        </div>
        <div class="r-comparison-card r-comparison-tech">
          <div class="r-comparison-head">Technical</div>
          <p><.inline_nodes nodes={@block["technical"] || []} glossary={@glossary} highlights={@highlights} /></p>
        </div>
      </div>
    </div>
    """
  end

  def block_node(%{block: %{"type" => "code"}} = assigns) do
    ~H"""
    <figure class="r-code-block" id={@block["id"]} data-node-id={@block["id"]}>
      <div :if={@block["filename"] || @block["language"]} class="r-code-header">
        <span :if={@block["filename"]} class="r-code-filename"><%= @block["filename"] %></span>
        <span :if={@block["language"]} class="r-code-lang"><%= @block["language"] %></span>
      </div>
      <pre><code><%= @block["content"] %></code></pre>
      <figcaption :if={@block["caption"]} class="r-code-caption"><%= @block["caption"] %></figcaption>
    </figure>
    """
  end

  def block_node(%{block: %{"type" => "figure"}} = assigns) do
    diagram = assigns.block["diagram"]
    img_src = safe_asset_src(assigns.block["src"], assigns.asset_base)
    pins = extract_diagram_pins(assigns.threads)

    assigns =
      assigns
      |> assign(:diagram, diagram)
      |> assign(:img_src, img_src)
      |> assign(:pins, pins)

    ~H"""
    <figure class="r-figure" id={@block["id"]} data-node-id={@block["id"]}>
      <img :if={@img_src} src={@img_src} alt={@block["alt"]} class="r-figure-img" loading="lazy" />
      <%= if @diagram do %>
        <%= if @diagram["format"] == "mermaid" do %>
          <div
            class={"r-mermaid-wrap #{if @can_comment, do: "r-mermaid-pinnable"}"}
            id={"mermaid-wrap-#{@block["id"]}"}
            data-node-id={@block["id"]}
            data-can-comment={to_string(@can_comment)}
            phx-hook={if @can_comment, do: "DiagramPin"}
          >
            <img
              src={"/api/v1/documents/#{@pub_id}/versions/#{@version_num}/diagrams/#{@block["id"]}"}
              alt={@block["alt"]}
              class="r-mermaid-img"
              loading="lazy"
            />
            <button
              :for={pin <- @pins}
              type="button"
              phx-click="toggle_node"
              phx-value-node-id={@block["id"]}
              class={"r-diagram-pin #{if pin.status == "open", do: "r-diagram-pin-open", else: "r-diagram-pin-resolved"}"}
              style={"left: #{pin.x}%; top: #{pin.y}%;"}
              title={pin.label}
            >
              <%= pin.index %>
            </button>
            <button
              :if={@can_comment}
              type="button"
              phx-click="open_composer"
              phx-value-node-id={@block["id"]}
              class="r-diagram-comment-btn"
              title="Comment on this diagram"
            >
              + Comment
            </button>
          </div>
          <details class="r-diagram-details">
            <summary>Mermaid source</summary>
            <pre class="r-diagram-pre"><%= @diagram["content"] %></pre>
          </details>
        <% else %>
          <pre class="r-diagram-pre"><%= @diagram["content"] %></pre>
        <% end %>
      <% end %>
      <figcaption :if={@block["caption"] && @block["caption"] != []} class="r-figure-caption">
        <.inline_nodes nodes={@block["caption"]} glossary={@glossary} highlights={extract_quote_highlights(@threads, @block["id"])} />
      </figcaption>
    </figure>
    """
  end

  def block_node(%{block: %{"type" => "table"}} = assigns) do
    highlights = extract_quote_highlights(assigns.threads, assigns.block["id"])
    assigns = assign(assigns, :highlights, highlights)

    ~H"""
    <div class="r-table-wrap" id={@block["id"]} data-node-id={@block["id"]}>
      <div class="r-table-scroll">
        <table class="r-table">
          <caption :if={@block["caption"]}>
            <.inline_nodes nodes={[%{"type" => "text", "text" => @block["caption"]}]} glossary={@glossary} highlights={@highlights} />
          </caption>
          <thead>
            <tr>
              <th :for={col <- @block["columns"] || []} class={"align-#{col["align"] || "left"}"}>
                <%= col["label"] %>
              </th>
            </tr>
          </thead>
          <tbody>
            <tr :for={row <- @block["rows"] || []}>
              <td
                :for={{cell, idx} <- Enum.with_index(row)}
                class={"align-#{get_in(@block, ["columns", Access.at(idx), "align"]) || "left"}"}
              >
                <.inline_nodes nodes={cell} glossary={@glossary} highlights={@highlights} />
              </td>
            </tr>
          </tbody>
        </table>
      </div>
    </div>
    """
  end

  def block_node(%{block: %{"type" => "chart"}} = assigns) do
    series = assigns.block["series"] || []
    all_points = Enum.flat_map(series, fn s -> s["points"] || [] end)
    labels = all_points |> Enum.map(& &1["label"]) |> Enum.uniq()
    max_val = all_points |> Enum.map(&(&1["value"] * 1.0)) |> Enum.max(fn -> 1.0 end) |> max(1.0)
    bar_w = if labels == [], do: 40.0, else: 460.0 / max(length(labels), 1)

    assigns =
      assigns
      |> assign(:series, series)
      |> assign(:labels, labels)
      |> assign(:max_val, max_val)
      |> assign(:bar_w, bar_w)

    ~H"""
    <figure class="r-chart" id={@block["id"]} data-node-id={@block["id"]}>
      <div :if={@block["title"]} class="r-chart-title"><%= @block["title"] %></div>
      <svg viewBox="0 0 560 220" class="r-chart-svg" role="img" aria-label={@block["title"] || "Chart"}>
        <line x1="60" y1="20" x2="60" y2="180" class="r-chart-axis" />
        <line x1="60" y1="180" x2="530" y2="180" class="r-chart-axis" />
        <%= if @block["unit"] do %>
          <text x="54" y="16" text-anchor="end" class="r-chart-label"><%= @block["unit"] %></text>
        <% end %>
        <%= if first_series = List.first(@series) do %>
          <%= for {pt, i} <- Enum.with_index(first_series["points"] || []) do %>
            <% val = pt["value"] * 1.0 %>
            <% h = Float.round(val / @max_val * 150.0, 2) %>
            <% x = Float.round(70.0 + i * @bar_w, 2) %>
            <% bw = Float.round(max(@bar_w * 0.62, 16.0), 2) %>
            <% y = Float.round(180.0 - h, 2) %>
            <rect x={x} y={y} width={bw} height={h} rx="3" class="r-chart-bar" />
            <text x={Float.round(x + bw / 2, 2)} y={Float.round(y - 5, 2)} text-anchor="middle" class="r-chart-label">
              <%= pt["value"] %>
            </text>
            <text x={Float.round(x + bw / 2, 2)} y="198" text-anchor="middle" class="r-chart-label">
              <%= pt["label"] %>
            </text>
          <% end %>
        <% end %>
      </svg>
      <figcaption :if={@block["caption"]} class="r-figure-caption"><%= @block["caption"] %></figcaption>
    </figure>
    """
  end

  def block_node(%{block: %{"type" => "callout"}} = assigns) do
    kind = assigns.block["kind"] || "note"
    highlights = extract_quote_highlights(assigns.threads, assigns.block["id"])
    assigns = assigns |> assign(:kind, kind) |> assign(:highlights, highlights)

    ~H"""
    <aside class={"r-callout r-callout-#{@kind}"} id={@block["id"]} data-node-id={@block["id"]}>
      <div class="r-callout-head">
        <span class="r-callout-kind"><%= @kind %></span>
        <span :if={@block["title"]} class="r-callout-title"><%= @block["title"] %></span>
      </div>
      <p :for={para <- @block["paragraphs"] || []}>
        <.inline_nodes nodes={para} glossary={@glossary} highlights={@highlights} />
      </p>
    </aside>
    """
  end

  def block_node(%{block: %{"type" => "definition"}} = assigns) do
    highlights = extract_quote_highlights(assigns.threads, assigns.block["id"])
    assigns = assign(assigns, :highlights, highlights)

    ~H"""
    <dl class="r-definition" id={@block["id"]} data-node-id={@block["id"]}>
      <dt class="r-definition-term"><%= @block["term"] %></dt>
      <dd class="r-definition-meaning">
        <.inline_nodes nodes={@block["meaning"] || []} glossary={@glossary} highlights={@highlights} />
      </dd>
    </dl>
    """
  end

  def block_node(%{block: %{"type" => "quote"}} = assigns) do
    highlights = extract_quote_highlights(assigns.threads, assigns.block["id"])
    assigns = assign(assigns, :highlights, highlights)

    ~H"""
    <figure class="r-quote" id={@block["id"]} data-node-id={@block["id"]}>
      <blockquote>
        <p :for={para <- @block["paragraphs"] || []}>
          <.inline_nodes nodes={para} glossary={@glossary} highlights={@highlights} />
        </p>
      </blockquote>
      <figcaption :if={@block["attribution"]} class="r-quote-attr">— <%= @block["attribution"] %></figcaption>
    </figure>
    """
  end

  def block_node(assigns), do: ~H""

  defp extract_diagram_pins(threads) when is_list(threads) do
    threads
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {%{root: ann}, idx} ->
      case ann.anchor_quote do
        q when is_binary(q) ->
          case Regex.run(~r/^Diagram pin \((\d{1,3})%,\s*(\d{1,3})%\)/, q) do
            [_, xs, ys] ->
              x = xs |> String.to_integer() |> min(96) |> max(4)
              y = ys |> String.to_integer() |> min(94) |> max(6)
              [%{x: x, y: y, index: idx, status: ann.status, label: ann.body}]

            _ ->
              []
          end

        _ ->
          []
      end
    end)
  end

  defp extract_diagram_pins(_), do: []

  defp extract_quote_highlights(threads, node_id) when is_list(threads) do
    threads
    |> Enum.flat_map(fn %{root: ann} ->
      q = ann.anchor_quote

      if is_binary(q) and String.length(String.trim(q)) >= 2 and
           not String.starts_with?(q, "Diagram pin (") do
        [%{quote: String.trim(q), status: ann.status, node_id: node_id, label: ann.body}]
      else
        []
      end
    end)
    |> Enum.sort_by(&(-String.length(&1.quote)))
  end

  defp extract_quote_highlights(_, _), do: []

  defp split_with_highlights(text, []), do: [{:plain, text}]

  defp split_with_highlights(text, highlights) when is_binary(text) do
    Enum.reduce(highlights, [{:plain, text}], fn hl, segments ->
      Enum.flat_map(segments, fn
        {:plain, chunk} ->
          split_once_insensitive(chunk, hl)

        other ->
          [other]
      end)
    end)
  end

  defp split_once_insensitive(chunk, %{quote: q} = hl) do
    case Regex.compile("(#{Regex.escape(q)})", "iu") do
      {:ok, re} ->
        case Regex.split(re, chunk, include_captures: true, parts: 3) do
          [matched] -> [{:plain, matched}]
          [before, matched, after_txt] ->
            [{:plain, before}, {:highlight, matched, hl}, {:plain, after_txt}]
            |> Enum.reject(fn
              {:plain, ""} -> true
              _ -> false
            end)
          _ ->
            [{:plain, chunk}]
        end

      _ ->
        [{:plain, chunk}]
    end
  end

  # ---------------------------------------------------------------------------
  # Inline Nodes with Glossary & Accepted-Definition Hover Tooltips
  # ---------------------------------------------------------------------------

  attr :nodes, :list, required: true
  attr :glossary, :map, required: true
  attr :highlights, :list, default: []

  def inline_nodes(assigns) do
    ~H"""
    <%= for node <- @nodes do %>
      <%= case node["type"] do %>
        <% "text" -> %>
          <%= for hseg <- split_with_highlights(node["text"] || "", @highlights) do %>
            <%= case hseg do %>
              <% {:highlight, matched, hl} -> %>
                <mark
                  class={"r-quote-mark r-quote-mark-#{hl.status}"}
                  phx-click="toggle_node"
                  phx-value-node-id={hl.node_id}
                  title={hl.label}
                ><%= matched %></mark>
              <% {:plain, chunk} -> %>
                <%= for seg <- split_text(chunk, @glossary) do %>
                  <%= case seg do %>
                    <% {:match, label, entry} -> %>
                      <.term_tooltip label={label} entry={entry} />
                    <% {:text, txt} -> %>
                      <%= txt %>
                  <% end %>
                <% end %>
            <% end %>
          <% end %>
        <% "strong" -> %>
          <strong><.inline_nodes nodes={node["children"] || []} glossary={@glossary} highlights={@highlights} /></strong>
        <% "em" -> %>
          <em><.inline_nodes nodes={node["children"] || []} glossary={@glossary} highlights={@highlights} /></em>
        <% "strike" -> %>
          <del><.inline_nodes nodes={node["children"] || []} glossary={@glossary} highlights={@highlights} /></del>
        <% "code" -> %>
          <code class="r-inline-code"><%= node["text"] %></code>
        <% "link" -> %>
          <%= if url = safe_href(node["href"]) do %>
            <a href={url} title={node["title"]} target="_blank" rel="noopener noreferrer"><%= node["text"] %></a>
          <% else %>
            <span><%= node["text"] %></span>
          <% end %>
        <% "cite" -> %>
          <a class="r-cite" href={"#ref-#{node["ref"]}"}><%= node["text"] %></a>
        <% "term" -> %>
          <% entry = lookup_term(@glossary, node["text"], node["ref"]) %>
          <%= if entry do %>
            <.term_tooltip label={node["text"]} entry={entry} fallback_ref={node["ref"]} />
          <% else %>
            <a :if={node["ref"]} class="r-term-link" href={"##{node["ref"]}"}><%= node["text"] %></a>
            <span :if={is_nil(node["ref"])}><%= node["text"] %></span>
          <% end %>
        <% _ -> %>
      <% end %>
    <% end %>
    """
  end

  attr :label, :string, required: true
  attr :entry, :map, required: true
  attr :fallback_ref, :string, default: nil

  defp term_tooltip(assigns) do
    ~H"""
    <span class="r-tooltip-wrap">
      <%= cond do %>
        <% @entry.href -> %>
          <a class="r-term-link r-term-dotted" href={@entry.href}><%= @label %></a>
        <% @fallback_ref -> %>
          <a class="r-term-link r-term-dotted" href={"##{@fallback_ref}"}><%= @label %></a>
        <% true -> %>
          <abbr class="r-term-dotted" title={@entry.meaning}><%= @label %></abbr>
      <% end %>
      <span class="r-tooltip" role="tooltip">
        <span class="r-tooltip-head">
          <strong><%= @entry.term %></strong>
          <span class={"r-tooltip-badge r-tooltip-badge-#{@entry.source}"}>
            <%= if @entry.source == :accepted, do: "accepted", else: "glossary" %>
          </span>
        </span>
        <span class="r-tooltip-body"><%= @entry.meaning %></span>
      </span>
    </span>
    """
  end

  # Helper for grouping flat annotations list into node threads
  def group_threads(annotations) when is_list(annotations) do
    {roots, replies} = Enum.split_with(annotations, &is_nil(&1.parent_id))
    replies_by_parent = Enum.group_by(replies, & &1.parent_id)

    Enum.map(roots, fn root ->
      %Annotation{} = root
      %{root: root, replies: Map.get(replies_by_parent, root.id, [])}
    end)
  end
end
