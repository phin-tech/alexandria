(() => {
  const csrfToken = document
    .querySelector("meta[name='csrf-token']")
    ?.getAttribute("content");

  if (!window.Phoenix || !window.LiveView) {
    console.error("Phoenix LiveView client scripts failed to load.");
    return;
  }

  const Hooks = {
    HtmlReportBridge: {
      mounted() {
        const expectedOrigin = this.el.dataset.sandboxOrigin || "";
        const canComment = this.el.dataset.canComment === "true";
        let pendingSelection = null;

        const getFrame = () => this.el.querySelector("[data-report-frame]");

        const parseAnchors = () => {
          try {
            const parsed = JSON.parse(this.el.dataset.anchors || "[]");
            return Array.isArray(parsed) ? parsed : [];
          } catch (_) {
            return [];
          }
        };

        const sendHighlights = () => {
          const frame = getFrame();
          if (!frame || !frame.contentWindow) return;
          frame.contentWindow.postMessage(
            { type: "alexandria:highlight_all", quotes: parseAnchors() },
            "*"
          );
        };

        const applyComposerQuote = (sel) => {
          const qInput = this.el.querySelector("[data-quote-input]");
          const pInput = this.el.querySelector("[data-prefix-input]");
          const sInput = this.el.querySelector("[data-suffix-input]");
          const preview = this.el.querySelector("[data-quote-preview]");
          const textEl = this.el.querySelector("[data-quote-text]");
          const floatBtn = this.el.querySelector("[data-float-quote]");

          if (sel && sel.quote) {
            pendingSelection = sel;
            if (qInput) qInput.value = sel.quote;
            if (pInput) pInput.value = sel.prefix || "";
            if (sInput) sInput.value = sel.suffix || "";
            if (textEl) {
              const clipped =
                sel.quote.length > 140 ? `${sel.quote.slice(0, 140)}…` : sel.quote;
              textEl.textContent = `“${clipped}”`;
            }
            if (preview) preview.hidden = false;
            if (floatBtn && canComment) floatBtn.hidden = false;
          } else {
            pendingSelection = null;
            if (qInput) qInput.value = "";
            if (pInput) pInput.value = "";
            if (sInput) sInput.value = "";
            if (preview) preview.hidden = true;
            if (floatBtn) floatBtn.hidden = true;
          }
        };

        const onMessage = (e) => {
          const frame = getFrame();
          if (!frame || e.source !== frame.contentWindow) return;
          // Opaque sandbox iframes without allow-same-origin report origin "null".
          if (e.origin !== "null" && e.origin !== expectedOrigin) return;
          const data = e.data;
          if (!data || typeof data !== "object") return;

          if (data.type === "alexandria:bridge_ready") {
            sendHighlights();
          } else if (data.type === "alexandria:selection" && canComment) {
            const quote = typeof data.quote === "string" ? data.quote.trim().slice(0, 400) : "";
            const prefix = typeof data.prefix === "string" ? data.prefix.slice(0, 64) : "";
            const suffix = typeof data.suffix === "string" ? data.suffix.slice(0, 64) : "";
            if (quote.length >= 2) {
              applyComposerQuote({ quote, prefix, suffix });
            } else if (!this.el.querySelector("[data-comment-textarea]")?.value?.trim()) {
              applyComposerQuote(null);
            }
          } else if (data.type === "alexandria:scroll_result" && data.id) {
            const miss = this.el.querySelector(`[data-miss-id="${CSS.escape(String(data.id))}"]`);
            if (miss) miss.hidden = Boolean(data.found);
          }
        };

        const onClick = (e) => {
          const clearBtn = e.target.closest("[data-quote-clear]");
          if (clearBtn) {
            e.preventDefault();
            applyComposerQuote(null);
            return;
          }

          const floatBtn = e.target.closest("[data-float-quote]");
          if (floatBtn && pendingSelection) {
            const sel = pendingSelection;
            this.pushEvent("report_toggle_comments", {});
            window.setTimeout(() => {
              applyComposerQuote(sel);
              this.el.querySelector("[data-comment-textarea]")?.focus();
            }, 60);
            return;
          }

          const quoteBtn = e.target.closest("[data-scroll-quote]");
          if (quoteBtn) {
            const frame = getFrame();
            if (!frame || !frame.contentWindow) return;
            const id = quoteBtn.dataset.scrollId || null;
            if (id) {
              const miss = this.el.querySelector(`[data-miss-id="${CSS.escape(id)}"]`);
              if (miss) miss.hidden = true;
            }
            frame.contentWindow.postMessage(
              {
                type: "alexandria:scroll_to",
                id,
                quote: quoteBtn.dataset.scrollQuote || "",
                prefix: quoteBtn.dataset.scrollPrefix || "",
                suffix: quoteBtn.dataset.scrollSuffix || "",
              },
              "*"
            );
          }
        };

        const onSubmit = (e) => {
          if (e.target.closest("[data-report-composer]")) {
            window.setTimeout(() => applyComposerQuote(null), 50);
          }
        };

        window.addEventListener("message", onMessage);
        this.el.addEventListener("click", onClick);
        this.el.addEventListener("submit", onSubmit);
        sendHighlights();

        this._cleanup = () => {
          window.removeEventListener("message", onMessage);
          this.el.removeEventListener("click", onClick);
          this.el.removeEventListener("submit", onSubmit);
        };
      },
      updated() {
        const frame = this.el.querySelector("[data-report-frame]");
        if (!frame || !frame.contentWindow) return;
        let quotes = [];
        try {
          const parsed = JSON.parse(this.el.dataset.anchors || "[]");
          if (Array.isArray(parsed)) quotes = parsed;
        } catch (_) {}
        frame.contentWindow.postMessage(
          { type: "alexandria:highlight_all", quotes },
          "*"
        );
      },
      destroyed() {
        this._cleanup?.();
      },
    },

    SelectionAnnotate: {
      mounted() {
        const canComment = this.el.dataset.canComment === "true";
        if (!canComment) return;

        const btn = document.createElement("button");
        btn.type = "button";
        btn.className = "r-selection-btn";
        btn.textContent = "Comment on selection";
        btn.hidden = true;
        document.body.appendChild(btn);

        let pending = null;

        const hide = () => {
          btn.hidden = true;
          pending = null;
        };

        const findNodeId = (node) => {
          const el = node?.nodeType === 1 ? node : node?.parentElement;
          const target = el?.closest(".r-node-content [data-node-id]");
          return target ? target.getAttribute("data-node-id") : null;
        };

        const handleSelect = () => {
          const sel = window.getSelection();
          if (!sel || sel.isCollapsed || sel.rangeCount === 0) {
            hide();
            return;
          }

          const quote = sel.toString().replace(/\s+/g, " ").trim();
          if (quote.length < 2) {
            hide();
            return;
          }

          const range = sel.getRangeAt(0);
          if (!this.el.contains(range.commonAncestorContainer)) {
            hide();
            return;
          }

          const nodeId =
            findNodeId(range.startContainer) ||
            findNodeId(range.commonAncestorContainer);
          if (!nodeId) {
            hide();
            return;
          }

          const rect = range.getBoundingClientRect();
          if (rect.width === 0 && rect.height === 0) {
            hide();
            return;
          }

          pending = { node_id: nodeId, quote: quote.slice(0, 1000) };
          btn.style.top = `${window.scrollY + rect.top - 40}px`;
          btn.style.left = `${window.scrollX + rect.left + rect.width / 2}px`;
          btn.hidden = false;
        };

        const onMouseUp = () => window.setTimeout(handleSelect, 10);
        const onMouseDown = (e) => {
          if (e.target !== btn) hide();
        };
        const onKeyDown = (e) => {
          if (e.key === "Escape") hide();
        };
        const onBtnClick = (e) => {
          e.preventDefault();
          e.stopPropagation();
          if (!pending) return;
          this.pushEvent("open_selection_composer", pending);
          window.getSelection()?.removeAllRanges();
          hide();
        };

        this.el.addEventListener("mouseup", onMouseUp);
        this.el.addEventListener("keyup", onMouseUp);
        document.addEventListener("mousedown", onMouseDown);
        document.addEventListener("keydown", onKeyDown);
        btn.addEventListener("click", onBtnClick);

        this._cleanup = () => {
          this.el.removeEventListener("mouseup", onMouseUp);
          this.el.removeEventListener("keyup", onMouseUp);
          document.removeEventListener("mousedown", onMouseDown);
          document.removeEventListener("keydown", onKeyDown);
          btn.removeEventListener("click", onBtnClick);
          btn.remove();
        };
      },
      destroyed() {
        this._cleanup?.();
      },
    },

    DiagramPin: {
      mounted() {
        const canComment = this.el.dataset.canComment === "true";
        if (!canComment) return;

        const onClick = (e) => {
          // Ignore clicks on existing pin markers or the corner "+ Comment" button
          if (e.target.closest("button")) return;
          const rect = this.el.getBoundingClientRect();
          if (rect.width === 0 || rect.height === 0) return;

          const x = Math.round(((e.clientX - rect.left) / rect.width) * 100);
          const y = Math.round(((e.clientY - rect.top) / rect.height) * 100);
          const clampedX = Math.max(4, Math.min(96, x));
          const clampedY = Math.max(6, Math.min(94, y));

          this.pushEvent("open_selection_composer", {
            node_id: this.el.dataset.nodeId,
            quote: `Diagram pin (${clampedX}%, ${clampedY}%)`,
          });
        };

        this.el.addEventListener("click", onClick);
        this._cleanup = () => this.el.removeEventListener("click", onClick);
      },
      destroyed() {
        this._cleanup?.();
      },
    },

    TipTapEditor: {
      mounted() {
        const cfgEl = document.getElementById(this.el.dataset.configId || "");
        if (!cfgEl || !cfgEl.dataset.config) {
          console.error("TipTapEditor: missing config element");
          return;
        }
        if (!window.AlexandriaEditor || typeof window.AlexandriaEditor.mount !== "function") {
          console.error("TipTapEditor: AlexandriaEditor bundle not loaded");
          return;
        }

        let cfg;
        try {
          cfg = JSON.parse(cfgEl.dataset.config);
        } catch (err) {
          console.error("TipTapEditor: invalid config JSON", err);
          return;
        }

        const pushAsync = (event, payload) =>
          new Promise((resolve, reject) => {
            this.pushEvent(event, payload, (reply) => {
              if (reply && reply.ok) {
                resolve(reply.annotation ?? reply);
              } else {
                reject(new Error((reply && reply.error) || "Request failed"));
              }
            });
          });

        let handle;
        try {
          handle = window.AlexandriaEditor.mount(this.el, {
            ...cfg,
            csrfToken: csrfToken || "",
            onResetDraft: (revision) => pushAsync("editor_reset_draft", { revision }),
            onPublish: async (xml, overwrite) => {
              if (cfg.createMode) {
                const reply = await new Promise((resolve, reject) => {
                  this.pushEvent("editor_publish_new", { xml }, (res) => {
                    if (res && res.ok) resolve(res);
                    else reject(new Error((res && res.error) || "Publish failed"));
                  });
                });
                window.location.href = reply.url;
                return { version: reply.version, url: reply.url };
              }

              const res = await fetch(
                `/api/v1/documents/${encodeURIComponent(cfg.pubId)}/draft/publish_xml`,
                {
                  method: "POST",
                  credentials: "same-origin",
                  headers: {
                    "content-type": "application/json",
                    "x-csrf-token": csrfToken || "",
                  },
                  body: JSON.stringify({
                    xml,
                    provenance: { harness: "tiptap-yjs-editor" },
                    overwrite: overwrite === true,
                  }),
                },
              );
              const data = await res.json().catch(() => ({}));
              if (!res.ok) {
                const details = Array.isArray(data.errors)
                  ? data.errors.map((e) => e.message).join("; ")
                  : data.message || data.error || `HTTP ${res.status}`;
                throw new Error(details || "Publish failed");
              }
              const ver = data.version?.version;
              return {
                version: ver,
                url: `/documents/${encodeURIComponent(cfg.pubId)}/v/${ver}`,
              };
            },
            onCreateAnnotation: (payload) =>
              pushAsync("editor_create_annotation", payload),
            onReviewAnnotation: (id, status, extra) =>
              pushAsync("editor_review_annotation", {
                id,
                status,
                ...(extra || {}),
              }),
            onReplyAnnotation: (parentId, nodeId, body) =>
              pushAsync("editor_reply_annotation", {
                parent_id: parentId,
                node_id: nodeId,
                body,
              }),
            onDeleteAnnotation: (id) =>
              pushAsync("editor_delete_annotation", { id }),
            onPromoteGlobal: (id) =>
              pushAsync("editor_promote_global", { id }).then(
                (reply) => ({ ok: true, proposed: reply?.term?.status === "proposed" }),
                (err) => ({ ok: false, error: err?.message || String(err) }),
              ),
            onUploadImage: cfg.createMode
              ? undefined
              : async (file) => {
                  const form = new FormData();
                  form.append("file", file);
                  const res = await fetch(
                    `/api/v1/documents/${encodeURIComponent(cfg.pubId)}/uploads`,
                    {
                      method: "POST",
                      credentials: "same-origin",
                      headers: { "x-csrf-token": csrfToken || "" },
                      body: form,
                    },
                  );
                  const data = await res.json().catch(() => ({}));
                  if (!res.ok) {
                    throw new Error(data.message || data.error || `Upload failed (${res.status})`);
                  }
                  return { name: data.name, url: data.url };
                },
          });
        } catch (err) {
          console.error("TipTapEditor: failed to mount editor", err);
          this.el.textContent = `Editor failed to load: ${err?.message || err}`;
          return;
        }

        this._editor = handle;
        this._draftRevision = cfg.draft?.revision ?? 0;
        this.handleEvent("version_published", (payload) => this._editor?.setPublished?.(payload));
        this.handleEvent("draft_reset", () => window.location.reload());
        this.handleEvent("annotations_updated", ({ annotations }) => {
          if (this._editor && Array.isArray(annotations)) {
            this._editor.setAnnotations(annotations);
          }
        });
        this.handleEvent("global_glossary_updated", ({ globalGlossary }) => {
          if (this._editor && typeof this._editor.setGlobalGlossary === "function" && Array.isArray(globalGlossary)) {
            this._editor.setGlobalGlossary(globalGlossary);
          }
        });
      },
      reconnected() {
        // The draft may have been discarded while this page was offline.
        try {
          const cfgEl = document.getElementById(this.el.dataset.configId || "");
          const revision = JSON.parse(cfgEl.dataset.config).draft?.revision ?? 0;
          if (revision !== this._draftRevision) window.location.reload();
        } catch (_) {}
      },
      destroyed() {
        this._editor?.destroy();
        this._editor = null;
      },
    },

    DocEditable: {
      mounted() {
        let lastSaved = this.el.innerText;
        let timer = null;
        let focused = false;

        const save = () => {
          const val = this.el.innerText;
          if (val === lastSaved) return;
          lastSaved = val;
          this.pushEvent("inline_edit", {
            node_id: this.el.dataset.nodeId,
            field: this.el.dataset.field,
            value: val,
          });
        };

        const onFocus = () => {
          focused = true;
          this.pushEvent("node_focus", { node_id: this.el.dataset.nodeId });
        };

        const onInput = () => {
          if (timer) window.clearTimeout(timer);
          timer = window.setTimeout(save, 450);
        };

        const onBlur = () => {
          focused = false;
          if (timer) {
            window.clearTimeout(timer);
            timer = null;
          }
          save();
        };

        const onKeyDown = (e) => {
          const field = this.el.dataset.field;
          const singleLine = ["title", "subtitle", "heading", "term", "label", "filename", "language", "caption", "attribution"].includes(field);
          if (singleLine && e.key === "Enter") {
            e.preventDefault();
            this.el.blur();
          }
        };

        this.el.addEventListener("focus", onFocus);
        this.el.addEventListener("input", onInput);
        this.el.addEventListener("blur", onBlur);
        this.el.addEventListener("keydown", onKeyDown);

        this._isFocused = () => focused;
        this._setLastSaved = (v) => {
          lastSaved = v;
        };
        this._cleanup = () => {
          if (timer) window.clearTimeout(timer);
          this.el.removeEventListener("focus", onFocus);
          this.el.removeEventListener("input", onInput);
          this.el.removeEventListener("blur", onBlur);
          this.el.removeEventListener("keydown", onKeyDown);
        };
      },
      beforeUpdate() {
        // Never stomp on what the user is actively typing
        if (this._isFocused?.()) {
          return false;
        }
      },
      updated() {
        this._setLastSaved?.(this.el.innerText);
      },
      destroyed() {
        this._cleanup?.();
      },
    },
  };

  const liveSocket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    params: { _csrf_token: csrfToken },
    hooks: Hooks,
    longPollFallbackMs: 2500,
  });

  liveSocket.connect();
  window.liveSocket = liveSocket;
})();
