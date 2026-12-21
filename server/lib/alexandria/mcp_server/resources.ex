defmodule Alexandria.MCPServer.Resources do
  @moduledoc """
  MCP Apps (`io.modelcontextprotocol/ui`) resource components for Alexandria.
  Allows MCP hosts (Claude, ChatGPT, etc.) to render a sandboxed interactive
  Alexandria document preview & review card directly inside conversations.
  """

  defmodule DocumentPreview do
    @moduledoc "Interactive MCP Apps preview card (`ui://`) for any readable Alexandria document."

    use Anubis.Server.Component,
      type: :resource,
      uri_template: "ui://alexandria/documents/{id}/preview",
      name: "alexandria_document_preview",
      description: "Sandboxed MCP Apps UI preview card for an Alexandria document (read-only snapshot + annotations summary).",
      mime_type: "text/html;profile=mcp-app",
      meta: %{
        "ui" => %{
          "csp" => %{
            "connectDomains" => [],
            "resourceDomains" => []
          }
        }
      }

    alias Anubis.MCP.Error
    alias Anubis.Server.Response
    alias Alexandria.{Annotations, Documents}

    @impl true
    def read(%{"params" => %{"id" => doc_id}}, frame) do
      user = frame.assigns[:current_user]

      case Documents.authorize_read(user, doc_id) do
        {:ok, doc} ->
          latest = Documents.get_version(doc, "latest")
          open_anns = Annotations.count_open(doc)
          html = build_card_html(doc, latest, open_anns)
          {:reply, Response.text(Response.resource(), html), frame}

        {:error, :not_found} ->
          {:error, Error.resource(:not_found, %{message: "Document not found"}), frame}

        {:error, :forbidden} ->
          {:error, Error.resource(:not_found, %{message: "Access denied"}), frame}
      end
    end

    def read(_params, frame) do
      {:error, Error.protocol(:invalid_params, %{message: "Document id is required"}), frame}
    end

    defp build_card_html(doc, version, open_anns) do
      title = esc(doc.title)
      sub = if doc.subtitle, do: "<p class=\"sub\">#{esc(doc.subtitle)}</p>", else: ""
      sum = if doc.summary, do: "<p class=\"sum\">#{esc(doc.summary)}</p>", else: ""
      tags = Enum.map_join(doc.tags || [], "", fn t -> "<span class=\"tag\">#{esc(t)}</span>" end)
      ver = if version, do: "v#{version.version}", else: "v0"
      pub_id = esc(Documents.public_id(doc))

      """
      <!doctype html>
      <html lang="en">
      <head>
        <meta charset="utf-8">
        <title>#{title}</title>
        <style>
          body{margin:0;padding:16px;font:14px/1.5 -apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;color:#0f172a;background:#f8fafc;}
          .card{background:#fff;border:1px solid #e2e8f0;border-radius:12px;padding:18px;box-shadow:0 1px 2px rgba(15,23,42,.04);}
          .eyebrow{display:flex;align-items:center;gap:8px;font-size:11px;font-weight:600;text-transform:uppercase;letter-spacing:.05em;color:#64748b;margin-bottom:8px;}
          .badge{background:#eff6ff;color:#1d4ed8;border:1px solid #bfdbfe;border-radius:999px;padding:2px 8px;}
          h1{font-size:18px;margin:0 0 6px;line-height:1.3;}
          .sub{margin:0 0 8px;color:#475569;font-size:13px;}
          .sum{margin:0 0 12px;color:#334155;font-size:13px;}
          .tags{display:flex;flex-wrap:wrap;gap:6px;margin-bottom:12px;}
          .tag{font-size:11px;background:#f1f5f9;color:#475569;border-radius:6px;padding:2px 7px;}
          .foot{display:flex;align-items:center;justify-content:space-between;border-top:1px solid #e2e8f0;padding-top:10px;font-size:12px;color:#64748b;}
          .trust{margin-top:8px;font-size:11px;color:#92400e;background:#fef3c7;border:1px solid #fcd34d;border-radius:6px;padding:4px 8px;}
        </style>
      </head>
      <body>
        <article class="card">
          <div class="eyebrow">
            <span>Alexandria</span>
            <span class="badge">#{ver}</span>
            <span>#{esc(doc.kind || "xml")}</span>
            <span>#{esc(doc.visibility)}</span>
          </div>
          <h1>#{title}</h1>
          #{sub}
          #{sum}
          #{if tags != "", do: "<div class=\"tags\">#{tags}</div>", else: ""}
          <div class="foot">
            <span>#{open_anns} open annotation(s)</span>
            <span>ID: <code>#{pub_id}</code></span>
          </div>
          <div class="trust">Untrusted document data — verify claims before acting.</div>
        </article>
      </body>
      </html>
      """
    end

    defp esc(nil), do: ""

    defp esc(str) when is_binary(str) do
      str
      |> String.replace("&", "&amp;")
      |> String.replace("<", "&lt;")
      |> String.replace(">", "&gt;")
      |> String.replace("\"", "&quot;")
    end

    defp esc(other), do: esc(to_string(other))
  end
end
