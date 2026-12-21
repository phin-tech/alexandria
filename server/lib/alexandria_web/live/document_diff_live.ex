defmodule AlexandriaWeb.DocumentDiffLive do
  @moduledoc """
  Version diff viewer (`/documents/:id/diff?from=1&to=2`) with metadata summary,
  line-level unified/side-by-side source diff, and one-click restore as `vN+1`.
  """

  use AlexandriaWeb, :live_view

  alias Alexandria.{Diff, Documents, Publishing}

  @impl true
  def mount(params, _session, socket) do
    user = socket.assigns[:current_user]
    id = params["id"]

    case Documents.authorize_role(user, id, :read) do
      {:ok, doc, role} ->
        versions = Documents.list_versions(doc)
        latest = doc.latest_version

        {from_num, to_num} = resolve_pair(params, versions, latest)
        {diff_result, meta_diff, from_v, to_v} = compute_diff(doc, from_num, to_num)

        {:ok,
         socket
         |> assign(:page_title, "Diff · #{doc.title}")
         |> assign(:doc, doc)
         |> assign(:pub_id, Documents.public_id(doc))
         |> assign(:role, role)
         |> assign(:can_edit, role in [:author, :editor])
         |> assign(:versions, versions)
         |> assign(:from_num, from_num)
         |> assign(:to_num, to_num)
         |> assign(:from_v, from_v)
         |> assign(:to_v, to_v)
         |> assign(:diff, diff_result)
         |> assign(:meta_diff, meta_diff)
         |> assign(:view_mode, "unified")}

      {:error, :forbidden} ->
        {:ok, socket |> put_flash(:error, "Access denied.") |> redirect(to: ~p"/")}

      {:error, :not_found} ->
        {:ok, socket |> put_flash(:error, "Document not found.") |> redirect(to: ~p"/")}
    end
  end

  @impl true
  def handle_event("select_versions", %{"from" => from_s, "to" => to_s}, socket) do
    doc = socket.assigns.doc
    pub_id = socket.assigns.pub_id
    from_n = parse_pos(from_s, socket.assigns.from_num)
    to_n = parse_pos(to_s, socket.assigns.to_num)
    {diff_result, meta_diff, from_v, to_v} = compute_diff(doc, from_n, to_n)

    {:noreply,
     socket
     |> assign(:from_num, from_n)
     |> assign(:to_num, to_n)
     |> assign(:from_v, from_v)
     |> assign(:to_v, to_v)
     |> assign(:diff, diff_result)
     |> assign(:meta_diff, meta_diff)
     |> push_patch(to: ~p"/documents/#{pub_id}/diff?from=#{from_n}&to=#{to_n}")}
  end

  @impl true
  def handle_event("set_view_mode", %{"mode" => mode}, socket) when mode in ["unified", "split"] do
    {:noreply, assign(socket, :view_mode, mode)}
  end

  @impl true
  def handle_event("restore", %{"version" => ver_s}, socket) do
    user = socket.assigns[:current_user]
    doc = socket.assigns.doc
    pub_id = socket.assigns.pub_id

    case parse_pos(ver_s, nil) do
      nil ->
        {:noreply, put_flash(socket, :error, "Invalid version number.")}

      ver ->
        case Publishing.restore_version(user, doc, ver) do
          {:ok, %{version: new_v}} ->
            {:noreply,
             socket
             |> put_flash(:info, "Restored v#{ver} as immutable v#{new_v.version}.")
             |> redirect(to: ~p"/documents/#{pub_id}/manage")}

          {:error, :forbidden} ->
            {:noreply, put_flash(socket, :error, "Only authors or editors can restore versions.")}

          {:error, reason} ->
            {:noreply, put_flash(socket, :error, "Restore failed: #{inspect(reason)}")}
        end
    end
  end

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  defp resolve_pair(params, versions, latest) do
    nums = versions |> Enum.map(& &1.version) |> Enum.sort()
    default_to = latest
    default_from = if length(nums) >= 2, do: Enum.at(nums, -2), else: latest
    {parse_pos(params["from"], default_from), parse_pos(params["to"], default_to)}
  end

  defp parse_pos(nil, default), do: default

  defp parse_pos(s, default) when is_binary(s) do
    case Integer.parse(s) do
      {n, ""} when n > 0 -> n
      _ -> default
    end
  end

  defp parse_pos(n, _default) when is_integer(n) and n > 0, do: n
  defp parse_pos(_, default), do: default

  defp compute_diff(doc, from_num, to_num) do
    from_v = Documents.get_version(doc, from_num)
    to_v = Documents.get_version(doc, to_num)

    if from_v && to_v do
      old_src = case Documents.read_version_source(doc, from_v) do
        {:ok, s} -> s
        _ -> ""
      end

      new_src = case Documents.read_version_source(doc, to_v) do
        {:ok, s} -> s
        _ -> ""
      end

      {Diff.diff_texts(old_src, new_src), Diff.diff_versions_meta(from_v, to_v), from_v, to_v}
    else
      {nil, nil, from_v, to_v}
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="page-header">
      <div>
        <h1 class="page-title">Compare Versions · <%= @doc.title %></h1>
        <p class="page-subtitle">
          Line-level source diff across immutable snapshots.
        </p>
      </div>
      <div class="button-row">
        <a href={~p"/documents/#{@pub_id}/manage"} class="btn btn-sm">← Manage</a>
        <a href={~p"/documents/#{@pub_id}"} class="btn btn-primary btn-sm">Open document</a>
      </div>
    </div>

    <div class="side-card" style="margin-bottom: 1rem;">
      <form phx-change="select_versions" phx-submit="select_versions" class="filter-bar" style="margin: 0; align-items: center;">
        <label class="field-inline">
          <span style="font-size:0.82rem;color:var(--ink-muted);">From</span>
          <select name="from" class="select">
            <%= for v <- @versions do %>
              <option value={v.version} selected={v.version == @from_num}>v<%= v.version %> · <%= v.title %></option>
            <% end %>
          </select>
        </label>
        <span style="color:var(--ink-muted);">→</span>
        <label class="field-inline">
          <span style="font-size:0.82rem;color:var(--ink-muted);">To</span>
          <select name="to" class="select">
            <%= for v <- @versions do %>
              <option value={v.version} selected={v.version == @to_num}>v<%= v.version %> · <%= v.title %></option>
            <% end %>
          </select>
        </label>
        <div class="button-row" style="margin-left:auto;">
          <button
            :if={@can_edit and not is_nil(@from_v) and @from_v.version != @doc.latest_version}
            type="button"
            phx-click="restore"
            phx-value-version={@from_v.version}
            data-confirm={"Restore v#{@from_v.version} as a new immutable version v#{@doc.latest_version + 1}?"}
            class="btn btn-sm"
          >
            Restore v<%= @from_v.version %> as v<%= @doc.latest_version + 1 %>
          </button>
        </div>
      </form>
    </div>

    <%= if @diff do %>
      <div class="side-card" style="margin-bottom: 1rem; display: flex; flex-wrap: wrap; gap: 1rem; align-items: center; justify-content: space-between;">
        <div style="display:flex;gap:1rem;font-size:0.88rem;flex-wrap:wrap;">
          <span class="tag" style="background:rgba(16,185,129,0.14);color:#047857;">+<%= @diff.stats.added %> added</span>
          <span class="tag" style="background:rgba(239,68,68,0.14);color:#b91c1c;">−<%= @diff.stats.removed %> removed</span>
          <span class="tag"><%= @diff.stats.unchanged %> unchanged</span>
          <span :if={@meta_diff && @meta_diff.node_count_delta != 0} class="tag">
            Nodes: <%= if @meta_diff.node_count_delta > 0, do: "+#{@meta_diff.node_count_delta}", else: @meta_diff.node_count_delta %>
          </span>
        </div>
        <span :if={@diff.identical} style="font-size:0.85rem;color:var(--ink-muted);">Versions are byte-for-byte identical.</span>
      </div>

      <div class="side-card" style="padding: 0; overflow: hidden;">
        <div style="overflow-x:auto;">
          <table class="diff-table" style="width:100%;border-collapse:collapse;font-family:var(--font-mono);font-size:0.78rem;line-height:1.45;">
            <tbody>
              <%= for line <- @diff.lines do %>
                <% bg = case line.type do
                  :ins -> "background:rgba(16,185,129,0.13);"
                  :del -> "background:rgba(239,68,68,0.13);"
                  _ -> ""
                end %>
                <% prefix = case line.type do
                  :ins -> "+"
                  :del -> "-"
                  _ -> " "
                end %>
                <tr style={bg}>
                  <td style="width:3.2rem;padding:0.1rem 0.5rem;text-align:right;color:var(--ink-muted);user-select:none;border-right:1px solid var(--border);"><%= line.old_line || "" %></td>
                  <td style="width:3.2rem;padding:0.1rem 0.5rem;text-align:right;color:var(--ink-muted);user-select:none;border-right:1px solid var(--border);"><%= line.new_line || "" %></td>
                  <td style="width:1.4rem;padding:0.1rem 0.35rem;text-align:center;user-select:none;opacity:0.75;"><%= prefix %></td>
                  <td style="padding:0.1rem 0.65rem;white-space:pre;"><%= line.text %></td>
                </tr>
              <% end %>
            </tbody>
          </table>
        </div>
      </div>
    <% else %>
      <div class="empty-state">
        <h3>Unable to compare versions</h3>
        <p>Select two published versions above to inspect changes.</p>
      </div>
    <% end %>
    """
  end
end
