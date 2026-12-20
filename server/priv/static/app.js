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
