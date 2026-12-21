(() => {
  const csrfToken = document
    .querySelector("meta[name='csrf-token']")
    ?.getAttribute("content");

  if (!window.Phoenix || !window.LiveView) {
    console.error("Phoenix LiveView client scripts failed to load.");
    return;
  }

  const Hooks = {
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
            onPublish: async (xml) => {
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
                    provenance: { source: "tiptap-yjs-editor" },
                  }),
                },
              );
              const data = await res.json().catch(() => ({}));
              if (!res.ok) {
                const details = Array.isArray(data.errors)
                  ? data.errors.map((e) => e.message).join("; ")
                  : data.error || `HTTP ${res.status}`;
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
        this.handleEvent("annotations_updated", ({ annotations }) => {
          if (this._editor && Array.isArray(annotations)) {
            this._editor.setAnnotations(annotations);
          }
        });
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
