defmodule AlexandriaWeb.SandboxPlug do
  @moduledoc """
  Isolated HTTP endpoint serving interactive self-contained HTML reports on a
  separate origin from the main Alexandria application.

  Security properties:
  - Zero session cookies, zero API routes, zero access to the main router.
  - Requires a short-lived `Phoenix.Token` capability token scoped to `{doc_id, version}`.
  - Verifies the document still exists and has `kind == "html"` (XML docs are never served here).
  - Strict CSP blocks external network exfiltration (`connect-src data: blob:`), form submission,
    and unauthorized framing (`frame-ancestors`).
  """

  @behaviour Plug

  import Plug.Conn

  alias Alexandria.{Documents, Sandbox}

  @impl true
  def init(opts), do: opts

  @impl true
  def call(%Plug.Conn{method: "GET", path_info: ["health"]} = conn, _opts) do
    conn
    |> put_resp_content_type("text/plain")
    |> send_resp(:ok, "ok")
  end

  def call(%Plug.Conn{method: "GET", path_info: ["sandbox", "reports", token]} = conn, _opts) do
    with {:ok, %{doc_id: doc_id, version: version_num}} <- Sandbox.verify_version_token(token),
         %{} = doc <- Documents.get_document(doc_id),
         true <- doc.kind == "html",
         %{} = version <- Documents.get_version(doc, version_num),
         {:ok, html_bytes} <- Documents.read_artifact(version.rendered_key) do
      ancestors = Sandbox.frame_ancestors()

      csp =
        "default-src 'none'; " <>
          "script-src 'unsafe-inline' 'unsafe-eval' blob: data:; " <>
          "style-src 'unsafe-inline' data:; " <>
          "img-src data: blob:; " <>
          "font-src data:; " <>
          "media-src data: blob:; " <>
          "worker-src blob:; " <>
          "connect-src data: blob:; " <>
          "form-action 'none'; " <>
          "base-uri 'none'; " <>
          "frame-ancestors #{ancestors}"

      conn
      |> put_resp_header("content-security-policy", csp)
      |> put_resp_header("x-content-type-options", "nosniff")
      |> put_resp_header("referrer-policy", "no-referrer")
      |> put_resp_header("cross-origin-opener-policy", "same-origin")
      |> put_resp_header("cache-control", "private, no-store")
      |> put_resp_header("content-type", "text/html; charset=utf-8")
      |> send_resp(:ok, inject_bridge(html_bytes))
    else
      {:error, :expired} ->
        send_error(conn, :forbidden, "Report link expired. Reload Alexandria to view.")

      {:error, :invalid} ->
        send_error(conn, :forbidden, "Invalid report token.")

      nil ->
        send_error(conn, :not_found, "Report not found.")

      false ->
        send_error(conn, :forbidden, "Document is not an interactive HTML report.")

      {:error, :not_found} ->
        send_error(conn, :not_found, "Report artifact not found.")

      _ ->
        send_error(conn, :internal_server_error, "Failed to load report.")
    end
  end

  def call(conn, _opts) do
    send_error(conn, :not_found, "Not found.")
  end

  defp send_error(conn, status, message) do
    conn
    |> put_resp_header("content-security-policy", "default-src 'none'; frame-ancestors 'none'")
    |> put_resp_header("x-content-type-options", "nosniff")
    |> put_resp_header("cache-control", "private, no-store")
    |> put_resp_content_type("text/plain")
    |> send_resp(status, message)
  end

  # Appends a tiny read-only postMessage bridge at serve time so readers can
  # highlight text inside the sandboxed report and jump back from comments.
  # Never mutates the stored HTML artifact or its SHA-256 hash.
  defp inject_bridge(html) when is_binary(html) do
    snippet = bridge_snippet()

    case Regex.run(~r/<\/body\s*>/i, html, return: :index) do
      [{idx, _len}] ->
        binary_part(html, 0, idx) <> snippet <> binary_part(html, idx, byte_size(html) - idx)

      _ ->
        html <> snippet
    end
  end

  defp bridge_snippet do
    ~S"""
    <div data-alexandria-banner style="position:sticky;top:0;z-index:2147483647;display:flex;align-items:center;justify-content:center;gap:8px;padding:5px 12px;font:500 11px/1.3 -apple-system,BlinkMacSystemFont,'Segoe UI',sans-serif;background:#fef3c7;color:#78350f;border-bottom:1px solid #f59e0b;">
      <span>Sandboxed interactive report · User- or AI-generated content. Verify before relying on it.</span>
    </div>
    <style data-alexandria-bridge>
    ::highlight(ax-comments){background-color:rgba(245,158,11,0.22);}
    ::highlight(ax-active){background-color:rgba(245,158,11,0.5);}
    </style>
    <script data-alexandria-bridge>
    (()=>{try{
      if(window.parent===window)return;
      const MAX_Q=400,CTX=32,SKIP=/^(SCRIPT|STYLE|NOSCRIPT|TEXTAREA|INPUT|SELECT|TEMPLATE)$/i;
      const collectText=()=>{
        const nodes=[];let full="",pos=0;
        const w=document.createTreeWalker(document.body||document.documentElement,NodeFilter.SHOW_TEXT,{
          acceptNode(n){
            if(!n.nodeValue)return NodeFilter.FILTER_REJECT;
            const p=n.parentElement;
            if(!p||SKIP.test(p.tagName))return NodeFilter.FILTER_REJECT;
            return NodeFilter.FILTER_ACCEPT;
          }
        });
        let n;while((n=w.nextNode())){
          const v=n.nodeValue;
          nodes.push({node:n,start:pos,end:pos+v.length});
          full+=v;pos+=v.length;
        }
        return{nodes,full};
      };
      const rangeFor=(idx,len,nodes)=>{
        if(idx<0||len<=0)return null;
        const endIdx=idx+len;let sN,sO,eN,eO;
        for(const item of nodes){
          if(!sN&&idx>=item.start&&idx<item.end){sN=item.node;sO=idx-item.start;}
          if(endIdx>item.start&&endIdx<=item.end){eN=item.node;eO=endIdx-item.start;break;}
        }
        if(!sN||!eN)return null;
        try{const r=document.createRange();r.setStart(sN,sO);r.setEnd(eN,eO);return r;}catch(_){return null;}
      };
      const findIdx=(full,quote,prefix,suffix)=>{
        if(!quote)return{idx:-1,len:0};
        if(prefix||suffix){
          const p=prefix||"",s=suffix||"";
          let from=0;
          while(from<=full.length){
            const i=full.indexOf(quote,from);
            if(i===-1)break;
            const before=p?full.slice(Math.max(0,i-p.length),i):"";
            const after=s?full.slice(i+quote.length,i+quote.length+s.length):"";
            if((!p||before===p)&&(!s||after===s))return{idx:i,len:quote.length};
            from=i+1;
          }
        }
        const exact=full.indexOf(quote);
        if(exact!==-1)return{idx:exact,len:quote.length};
        const norm=str=>{
          const map=[];let out="",prevWs=false;
          for(let i=0;i<str.length;i++){
            const ch=str[i];
            if(/\s/.test(ch)){if(!prevWs&&out.length){out+=" ";map.push(i);prevWs=true;}}
            else{out+=ch.toLowerCase();map.push(i);prevWs=false;}
          }
          return{out:out.trimEnd(),map};
        };
        const nf=norm(full),nq=norm(quote).out;
        if(!nq)return{idx:-1,len:0};
        const ni=nf.out.indexOf(nq);
        if(ni===-1)return{idx:-1,len:0};
        const start=nf.map[ni],last=nf.map[ni+nq.length-1];
        return{idx:start,len:last-start+1};
      };
      const setHighlight=(name,ranges)=>{
        if(window.CSS&&CSS.highlights&&typeof Highlight==="function"){
          if(ranges.length)CSS.highlights.set(name,new Highlight(...ranges));
          else CSS.highlights.delete(name);
          return true;
        }
        return false;
      };
      const sendSelection=()=>{
        const sel=window.getSelection();
        if(!sel||sel.isCollapsed||!sel.rangeCount){
          window.parent.postMessage({type:"alexandria:selection",quote:""},"*");
          return;
        }
        const raw=sel.toString();
        const quote=raw.replace(/\s+/g," ").trim();
        if(quote.length<2){
          window.parent.postMessage({type:"alexandria:selection",quote:""},"*");
          return;
        }
        const trimmed=quote.slice(0,MAX_Q);
        let prefix="",suffix="";
        try{
          const {nodes,full}=collectText();
          const r=sel.getRangeAt(0);
          let abs=-1;
          for(const item of nodes){if(item.node===r.startContainer){abs=item.start+r.startOffset;break;}}
          if(abs>=0){
            prefix=full.slice(Math.max(0,abs-CTX),abs);
            const afterStart=Math.min(full.length,abs+raw.length);
            suffix=full.slice(afterStart,afterStart+CTX);
          }
        }catch(_){}
        window.parent.postMessage({type:"alexandria:selection",quote:trimmed,prefix,suffix},"*");
      };
      let timer=null;
      const schedule=()=>{clearTimeout(timer);timer=setTimeout(sendSelection,40);};
      document.addEventListener("mouseup",schedule);
      document.addEventListener("keyup",schedule);
      let activeTimer=null;
      window.addEventListener("message",(e)=>{
        if(e.source!==window.parent)return;
        const d=e.data;if(!d||typeof d!=="object")return;
        if(d.type==="alexandria:highlight_all"&&Array.isArray(d.quotes)){
          const {nodes,full}=collectText();
          const ranges=[];
          for(const q of d.quotes.slice(0,100)){
            if(!q||typeof q.quote!=="string")continue;
            const m=findIdx(full,q.quote,q.prefix||"",q.suffix||"");
            const r=rangeFor(m.idx,m.len,nodes);
            if(r)ranges.push(r);
          }
          setHighlight("ax-comments",ranges);
        }else if(d.type==="alexandria:scroll_to"&&typeof d.quote==="string"){
          const {nodes,full}=collectText();
          const m=findIdx(full,d.quote,d.prefix||"",d.suffix||"");
          const r=rangeFor(m.idx,m.len,nodes);
          if(r){
            const el=r.startContainer.nodeType===1?r.startContainer:r.startContainer.parentElement;
            if(el&&el.scrollIntoView)el.scrollIntoView({behavior:"smooth",block:"center"});
            if(setHighlight("ax-active",[r])){
              clearTimeout(activeTimer);
              activeTimer=setTimeout(()=>setHighlight("ax-active",[]),3200);
            }else{
              const sel=window.getSelection();sel.removeAllRanges();sel.addRange(r);
            }
            window.parent.postMessage({type:"alexandria:scroll_result",id:d.id||null,found:true},"*");
          }else{
            window.parent.postMessage({type:"alexandria:scroll_result",id:d.id||null,found:false},"*");
          }
        }
      });
      window.parent.postMessage({type:"alexandria:bridge_ready"},"*");
    }catch(_){}})();
    </script>
    """
  end
end
