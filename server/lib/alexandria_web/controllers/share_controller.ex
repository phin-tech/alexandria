defmodule AlexandriaWeb.ShareController do
  @moduledoc """
  Handles unlisted capability share links (`/s/:token`), chrome-less iframe
  embeds (`/embed/:id`, `/embed/s/:token`), pending invite redemption
  (`/invites/:token`), Slide/Presentation mode (`/documents/:id/present`),
  Print/PDF export (`/documents/:id/print`), and `.docx` export
  (`/documents/:id/export/docx`).
  """

  use AlexandriaWeb, :controller

  alias Alexandria.{Documents, Export.Docx}

  # ---------------------------------------------------------------------------
  # Unlisted capability share link reader
  # ---------------------------------------------------------------------------

  def show_shared(conn, %{"token" => token}) do
    case Documents.verify_share_token(token) do
      {:ok, doc, _link} ->
        render_version_html(conn, doc, "latest", mode: :shared, token: token)

      {:error, :expired_or_revoked} ->
        conn |> put_status(:gone) |> text("This share link has expired or been revoked.")

      {:error, _} ->
        conn |> put_status(:not_found) |> text("Share link not found.")
    end
  end

  # ---------------------------------------------------------------------------
  # Chrome-less external iframe embed
  # ---------------------------------------------------------------------------

  def embed(conn, %{"id" => id}) do
    case Documents.authorize_read(conn.assigns[:current_user], id) do
      {:ok, doc} ->
        if doc.visibility == "shared" do
          render_version_html(conn, doc, "latest", mode: :embed)
        else
          conn |> put_status(:forbidden) |> text("Only shared documents can be embedded without a share link.")
        end

      {:error, :forbidden} ->
        conn |> put_status(:forbidden) |> text("Access denied.")

      {:error, _} ->
        conn |> put_status(:not_found) |> text("Document not found.")
    end
  end

  def embed_shared(conn, %{"token" => token}) do
    case Documents.verify_share_token(token) do
      {:ok, doc, _link} ->
        render_version_html(conn, doc, "latest", mode: :embed, token: token)

      {:error, :expired_or_revoked} ->
        conn |> put_status(:gone) |> text("This embed link has expired or been revoked.")

      {:error, _} ->
        conn |> put_status(:not_found) |> text("Embed link not found.")
    end
  end

  # ---------------------------------------------------------------------------
  # Pending invite redemption
  # ---------------------------------------------------------------------------

  def accept_invite(conn, %{"token" => token}) do
    case conn.assigns[:current_user] do
      nil ->
        conn
        |> put_session(:pending_invite_token, token)
        |> put_flash(:info, "Sign in or create an account to accept your document invitation.")
        |> redirect(to: ~p"/login")

      user ->
        case Documents.redeem_invite_token(user, token) do
          {:ok, doc} ->
            conn
            |> put_flash(:info, "Invitation accepted! You now have access to \"#{doc.title}\".")
            |> redirect(to: ~p"/documents/#{Documents.public_id(doc)}")

          {:error, :expired} ->
            conn |> put_flash(:error, "This invitation has expired.") |> redirect(to: ~p"/")

          {:error, _} ->
            conn |> put_flash(:error, "Invitation not found.") |> redirect(to: ~p"/")
        end
    end
  end

  # ---------------------------------------------------------------------------
  # Print / Save as PDF view
  # ---------------------------------------------------------------------------

  def print_doc(conn, %{"id" => id} = params) do
    ver = params["version"] || "latest"

    case Documents.authorize_read(conn.assigns[:current_user], id) do
      {:ok, doc} ->
        render_version_html(conn, doc, ver, mode: :print)

      {:error, :forbidden} ->
        conn |> put_status(:forbidden) |> text("Access denied.")

      {:error, _} ->
        conn |> put_status(:not_found) |> text("Document not found.")
    end
  end

  # ---------------------------------------------------------------------------
  # Presentation / Slide Deck Mode
  # ---------------------------------------------------------------------------

  def present(conn, %{"id" => id} = params) do
    ver = params["version"] || "latest"

    with {:ok, doc} <- Documents.authorize_read(conn.assigns[:current_user], id),
         %{} = version <- Documents.get_version(doc, ver),
         {:ok, ast_json} <- Documents.read_artifact(version.ast_key),
         {:ok, ast} <- Jason.decode(ast_json) do
      slides = build_slides(doc, version, ast)
      html = build_presentation_html(doc, version, slides)

      conn
      |> put_resp_header("content-security-policy", "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src 'self' https: http: data:")
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_content_type("text/html; charset=utf-8")
      |> send_resp(:ok, html)
    else
      {:error, :forbidden} -> conn |> put_status(:forbidden) |> text("Access denied.")
      _ -> conn |> put_status(:not_found) |> text("Document not found.")
    end
  end

  # ---------------------------------------------------------------------------
  # DOCX export
  # ---------------------------------------------------------------------------

  def export_docx(conn, %{"id" => id} = params) do
    ver = params["version"] || "latest"

    with {:ok, doc} <- Documents.authorize_read(conn.assigns[:current_user], id),
         %{} = version <- Documents.get_version(doc, ver),
         {:ok, ast_json} <- Documents.read_artifact(version.ast_key),
         {:ok, ast} <- Jason.decode(ast_json),
         {:ok, bytes} <- Docx.from_ast(ast) do
      filename = "#{Documents.slugify(doc.slug || doc.title) || "document"}-v#{version.version}.docx"

      conn
      |> put_resp_header("content-disposition", ~s(attachment; filename="#{filename}"))
      |> put_resp_content_type("application/vnd.openxmlformats-officedocument.wordprocessingml.document")
      |> send_resp(:ok, bytes)
    else
      {:error, :forbidden} -> conn |> put_status(:forbidden) |> text("Access denied.")
      _ -> conn |> put_status(:not_found) |> text("Unable to export DOCX.")
    end
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp render_version_html(conn, doc, ver, opts) do
    mode = Keyword.get(opts, :mode, :shared)

    case Documents.get_version(doc, ver) do
      nil ->
        conn |> put_status(:not_found) |> text("Version not found.")

      version ->
        if doc.kind == "html" do
          url = Alexandria.Sandbox.report_url(doc.id, version.version)

          html = """
          <!doctype html>
          <html lang="en">
          <head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>#{esc(doc.title)}</title>
          <style>html,body{margin:0;height:100%;font-family:system-ui,sans-serif;}iframe{width:100%;height:100%;border:0;}</style></head>
          <body><iframe src="#{esc(url)}" sandbox="allow-scripts allow-downloads" referrerpolicy="no-referrer" title="#{esc(doc.title)}"></iframe></body>
          </html>
          """

          csp =
            case mode do
              :embed -> "default-src 'none'; style-src 'unsafe-inline'; frame-src 'self' #{Alexandria.Sandbox.sandbox_origin()}; frame-ancestors *"
              _ -> "default-src 'none'; style-src 'unsafe-inline'; frame-src 'self' #{Alexandria.Sandbox.sandbox_origin()}; frame-ancestors 'self'"
            end

          conn
          |> put_resp_header("content-security-policy", csp)
          |> put_resp_header("x-content-type-options", "nosniff")
          |> put_resp_content_type("text/html; charset=utf-8")
          |> send_resp(:ok, html)
        else
          with {:ok, html_bytes} <- Documents.read_artifact(version.rendered_key) do
            csp =
              case mode do
                :embed -> "default-src 'none'; style-src 'unsafe-inline'; img-src 'self' https: http: data:; frame-ancestors *"
                :print -> "default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; img-src 'self' https: http: data:; frame-ancestors 'self'"
                _ -> "default-src 'none'; style-src 'unsafe-inline'; img-src 'self' https: http: data:; frame-ancestors 'self'"
              end

            final_html =
              cond do
                mode == :print -> inject_print_bar(html_bytes, doc, version)
                token = opts[:token] -> use_shared_assets(html_bytes, doc, version, token)
                true -> html_bytes
              end

            conn
            |> put_resp_header("content-security-policy", csp)
            |> put_resp_header("x-content-type-options", "nosniff")
            |> put_resp_header("referrer-policy", "no-referrer")
            |> put_resp_content_type("text/html; charset=utf-8")
            |> send_resp(:ok, final_html)
          else
            _ -> conn |> put_status(:not_found) |> text("Rendered artifact unavailable.")
          end
        end
    end
  end

  # Share-link visitors cannot read a private document's API asset URLs.
  defp use_shared_assets(html, doc, version, token) do
    String.replace(
      html,
      "/api/v1/documents/#{doc.id}/versions/#{version.version}/assets/",
      "/s/#{token}/assets/"
    )
  end

  defp inject_print_bar(html, doc, version) do
    bar = """
    <style data-print-bar>
      .ax-print-bar{position:sticky;top:0;z-index:99;display:flex;align-items:center;justify-content:space-between;gap:12px;padding:10px 20px;background:#0f172a;color:#fff;font:500 13px/1.3 system-ui,sans-serif;}
      .ax-print-bar button,.ax-print-bar a{background:#fff;color:#0f172a;border:0;border-radius:6px;padding:6px 12px;font-weight:600;text-decoration:none;cursor:pointer;}
      @media print{.ax-print-bar{display:none!important;}}
    </style>
    <div class="ax-print-bar">
      <span>#{esc(doc.title)} · v#{version.version} — Print / Save as PDF</span>
      <span style="display:flex;gap:8px;">
        <a href="/documents/#{esc(Documents.public_id(doc))}">Back</a>
        <button onclick="window.print()">Print / Save PDF</button>
      </span>
    </div>
    """

    case Regex.run(~r/<body[^>]*>/i, html, return: :index) do
      [{idx, len}] ->
        pos = idx + len
        binary_part(html, 0, pos) <> bar <> binary_part(html, pos, byte_size(html) - pos)

      _ ->
        bar <> html
    end
  end

  defp build_slides(doc, version, ast) do
    cover = %{
      "kind" => "cover",
      "title" => ast["title"] || doc.title,
      "subtitle" => ast["subtitle"] || doc.subtitle,
      "meta" => "v#{version.version} · Alexandria"
    }

    sections =
      (ast["sections"] || [])
      |> Enum.map(fn sec ->
        body =
          (sec["children"] || [])
          |> Enum.map(&render_slide_block/1)
          |> Enum.join("\n")

        %{"kind" => "section", "title" => sec["heading"] || "", "body_html" => body}
      end)

    refs =
      case ast["references"] || [] do
        [] ->
          []

        list ->
          items =
            Enum.map_join(list, "", fn r ->
              "<li><strong>#{esc(r["title"] || "")}</strong>#{if r["year"], do: " (#{esc(r["year"])})", else: ""}#{if r["url"], do: " — <a href=\"#{esc(r["url"])}\" target=\"_blank\" rel=\"noopener\">#{esc(r["url"])}</a>", else: ""}</li>"
            end)

          [%{"kind" => "section", "title" => "References", "body_html" => "<ul>#{items}</ul>"}]
      end

    [cover | sections ++ refs]
  end

  defp render_slide_block(%{"type" => "paragraph", "children" => inlines}),
    do: "<p>#{render_slide_inlines(inlines)}</p>"

  defp render_slide_block(%{"type" => "list", "ordered" => ord, "items" => items}) do
    tag = if ord, do: "ol", else: "ul"
    lis = Enum.map_join(items, "", fn i -> "<li>#{render_slide_inlines(i)}</li>" end)
    "<#{tag}>#{lis}</#{tag}>"
  end

  defp render_slide_block(%{"type" => "code", "content" => c, "language" => lang}),
    do: "<pre><code>#{if lang, do: "<!-- #{esc(lang)} -->", else: ""}#{esc(c || "")}</code></pre>"

  defp render_slide_block(%{"type" => "callout", "title" => t, "paragraphs" => ps}) do
    body = Enum.map_join(ps, "", fn p -> "<p>#{render_slide_inlines(p)}</p>" end)
    "<blockquote>#{if t, do: "<strong>#{esc(t)}</strong> ", else: ""}#{body}</blockquote>"
  end

  defp render_slide_block(%{"type" => "comparison", "label" => l, "plain" => p, "technical" => t}) do
    "<div class=\"s-cmp\"><div><h4>Plain#{if l, do: " · #{esc(l)}", else: ""}</h4><p>#{render_slide_inlines(p)}</p></div><div><h4>Technical</h4><p>#{render_slide_inlines(t)}</p></div></div>"
  end

  defp render_slide_block(%{"type" => "quote", "paragraphs" => ps, "attribution" => a}) do
    body = Enum.map_join(ps, "", fn p -> "<p>#{render_slide_inlines(p)}</p>" end)
    "<blockquote>#{body}#{if a, do: "<cite>— #{esc(a)}</cite>", else: ""}</blockquote>"
  end

  defp render_slide_block(%{"type" => "math", "content" => c, "caption" => cap}),
    do: "<div class=\"s-math\">#{esc(c || "")}#{if cap, do: "<small>#{esc(cap)}</small>", else: ""}</div>"

  defp render_slide_block(%{"type" => "definition", "term" => t, "meaning" => m}),
    do: "<p><strong>#{esc(t || "")}:</strong> #{render_slide_inlines(m)}</p>"

  defp render_slide_block(%{"type" => "table", "columns" => cols, "rows" => rows}) do
    th = Enum.map_join(cols, "", fn c -> "<th>#{esc(c["label"] || "")}</th>" end)
    tr = Enum.map_join(rows, "", fn r -> "<tr>" <> Enum.map_join(r, "", fn cell -> "<td>#{render_slide_inlines(cell)}</td>" end) <> "</tr>" end)
    "<table><thead><tr>#{th}</tr></thead><tbody>#{tr}</tbody></table>"
  end

  defp render_slide_block(%{"type" => "section", "heading" => h, "children" => c}),
    do: "<h3>#{esc(h || "")}</h3>" <> Enum.map_join(c, "\n", &render_slide_block/1)

  defp render_slide_block(%{"type" => "figure", "alt" => alt}),
    do: "<p class=\"s-fig\">[Figure: #{esc(alt || "")}]</p>"

  defp render_slide_block(%{"type" => "chart", "title" => t}),
    do: "<p class=\"s-fig\">[Chart: #{esc(t || "Chart")}]</p>"

  defp render_slide_block(_), do: ""

  defp render_slide_inlines(list) when is_list(list) do
    Enum.map_join(list, "", fn
      %{"type" => "text", "text" => t} -> esc(t)
      %{"type" => "strong", "children" => c} -> "<strong>#{render_slide_inlines(c)}</strong>"
      %{"type" => "em", "children" => c} -> "<em>#{render_slide_inlines(c)}</em>"
      %{"type" => "strike", "children" => c} -> "<del>#{render_slide_inlines(c)}</del>"
      %{"type" => "code", "text" => t} -> "<code>#{esc(t)}</code>"
      %{"type" => "math", "text" => t} -> "<em>#{esc(t)}</em>"
      %{"type" => "link", "text" => t, "href" => h} -> "<a href=\"#{esc(h)}\" target=\"_blank\" rel=\"noopener\">#{esc(t)}</a>"
      %{"type" => "cite", "text" => t} -> "<sup>[#{esc(t)}]</sup>"
      %{"type" => "term", "text" => t} -> "<em>#{esc(t)}</em>"
      _ -> ""
    end)
  end

  defp render_slide_inlines(_), do: ""

  defp build_presentation_html(doc, version, slides) do
    slides_html =
      slides
      |> Enum.with_index()
      |> Enum.map_join("\n", fn {s, idx} ->
        active = if idx == 0, do: " is-active", else: ""

        if s["kind"] == "cover" do
          """
          <section class="slide slide-cover#{active}" data-idx="#{idx}">
            <h1>#{esc(s["title"])}</h1>
            #{if s["subtitle"], do: "<p class=\"subtitle\">#{esc(s["subtitle"])}</p>", else: ""}
            <span class="meta">#{esc(s["meta"])}</span>
          </section>
          """
        else
          """
          <section class="slide#{active}" data-idx="#{idx}">
            <h2>#{esc(s["title"])}</h2>
            <div class="slide-body">#{s["body_html"]}</div>
          </section>
          """
        end
      end)

    """
    <!doctype html>
    <html lang="en">
    <head>
      <meta charset="utf-8">
      <meta name="viewport" content="width=device-width,initial-scale=1">
      <title>#{esc(doc.title)} — Slides</title>
      <style>
        *{box-sizing:border-box}
        html,body{margin:0;height:100%;font-family:system-ui,-apple-system,sans-serif;background:#0f172a;color:#f8fafc;overflow:hidden}
        .deck{position:relative;height:100vh;width:100vw;display:flex;align-items:center;justify-content:center;padding:3.5rem 4rem 5rem}
        .slide{display:none;max-width:1040px;width:100%;max-height:100%;overflow-y:auto;animation:fade .18s ease}
        .slide.is-active{display:block}
        .slide-cover{text-align:center}
        .slide-cover h1{font-size:clamp(2.2rem,5vw,3.8rem);margin:0 0 1rem;letter-spacing:-0.02em}
        .subtitle{font-size:1.35rem;color:#cbd5e1;max-width:44ch;margin:0 auto 2rem}
        .meta{font-size:0.9rem;color:#94a3b8;border:1px solid #334155;border-radius:999px;padding:0.35rem 0.9rem}
        .slide h2{font-size:clamp(1.6rem,3vw,2.5rem);margin:0 0 1.4rem;color:#93c5fd;border-bottom:1px solid #1e293b;padding-bottom:0.5rem}
        .slide-body{font-size:1.18rem;line-height:1.65;color:#e2e8f0}
        .slide-body p,.slide-body ul,.slide-body ol,.slide-body pre,.slide-body blockquote{margin:0 0 1rem}
        .slide-body pre{background:#020617;border:1px solid #334155;border-radius:10px;padding:1rem;font-size:0.92rem;overflow-x:auto}
        .slide-body blockquote{border-left:4px solid #3b82f6;padding:0.5rem 1rem;background:rgba(59,130,246,0.08);border-radius:6px}
        .slide-body table{width:100%;border-collapse:collapse;font-size:0.95rem;margin-bottom:1rem}
        .slide-body th,.slide-body td{border:1px solid #334155;padding:0.55rem 0.75rem;text-align:left}
        .slide-body th{background:#1e293b}
        .s-cmp{display:grid;grid-template-columns:1fr 1fr;gap:1.25rem}
        .s-cmp>div{background:#1e293b;border-radius:10px;padding:1rem}
        .s-cmp h4{margin:0 0 0.5rem;color:#93c5fd;font-size:0.9rem;text-transform:uppercase;letter-spacing:0.06em}
        .s-math{font-family:Georgia,serif;font-size:1.4rem;text-align:center;padding:1rem;background:#1e293b;border-radius:10px;margin:1rem 0}
        .s-math small{display:block;font-size:0.85rem;color:#94a3b8;margin-top:0.4rem}
        .s-fig{color:#94a3b8;font-style:italic}
        .hud{position:fixed;bottom:0;left:0;right:0;height:52px;display:flex;align-items:center;justify-content:space-between;padding:0 1.5rem;background:rgba(2,6,23,0.92);border-top:1px solid #1e293b}
        .hud button,.hud a{background:#1e293b;color:#f8fafc;border:1px solid #334155;border-radius:6px;padding:0.35rem 0.85rem;font-size:0.85rem;text-decoration:none;cursor:pointer}
        .hud button:hover,.hud a:hover{background:#334155}
        .progress{position:fixed;bottom:52px;left:0;height:3px;background:#3b82f6;transition:width .2s ease}
        @keyframes fade{from{opacity:0;transform:translateY(4px)}to{opacity:1;transform:none}}
      </style>
    </head>
    <body>
      <main class="deck">#{slides_html}</main>
      <div class="progress" id="prog"></div>
      <footer class="hud">
        <a href="/documents/#{esc(Documents.public_id(doc))}">← Exit slides</a>
        <span id="counter" style="font-size:0.85rem;color:#94a3b8;">1 / #{length(slides)} · v#{version.version}</span>
        <span style="display:flex;gap:8px;">
          <button type="button" id="prev">← Prev</button>
          <button type="button" id="next">Next →</button>
        </span>
      </footer>
      <script>
        (function(){
          var slides=Array.prototype.slice.call(document.querySelectorAll('.slide'));
          var i=0,counter=document.getElementById('counter'),prog=document.getElementById('prog');
          function show(n){
            i=Math.max(0,Math.min(slides.length-1,n));
            slides.forEach(function(s,idx){s.classList.toggle('is-active',idx===i);});
            counter.textContent=(i+1)+' / '+slides.length+' · v#{version.version}';
            prog.style.width=((i+1)/Math.max(1,slides.length)*100)+'%';
          }
          document.getElementById('prev').onclick=function(){show(i-1);};
          document.getElementById('next').onclick=function(){show(i+1);};
          document.addEventListener('keydown',function(e){
            if(e.key==='ArrowRight'||e.key===' '||e.key==='PageDown'){e.preventDefault();show(i+1);}
            else if(e.key==='ArrowLeft'||e.key==='PageUp'){e.preventDefault();show(i-1);}
            else if(e.key==='Home'){show(0);}
            else if(e.key==='End'){show(slides.length-1);}
            else if(e.key==='Escape'){window.location='/documents/#{esc(Documents.public_id(doc))}';}
          });
          show(0);
        })();
      </script>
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
    |> String.replace("'", "&#39;")
  end

  defp esc(other), do: esc(to_string(other))
end
