(() => {
  const KEY = "alexandria-theme";
  const MODES = ["system", "light", "dark"];
  const ICONS = { system: "◐", light: "☀", dark: "☾" };
  const LABELS = { system: "System", light: "Light", dark: "Dark" };

  function read() {
    try {
      const val = window.localStorage.getItem(KEY);
      return MODES.includes(val) ? val : "system";
    } catch {
      return "system";
    }
  }

  function apply(mode) {
    const root = document.documentElement;
    if (mode === "light" || mode === "dark") {
      root.dataset.theme = mode;
    } else {
      delete root.dataset.theme;
    }
    syncButtons(mode);
  }

  function syncButtons(mode) {
    const icon = ICONS[mode] || ICONS.system;
    const label = LABELS[mode] || LABELS.system;
    const next = LABELS[MODES[(MODES.indexOf(mode) + 1) % MODES.length]];
    document.querySelectorAll("[data-theme-toggle]").forEach((btn) => {
      btn.textContent = icon;
      btn.setAttribute("title", `Theme: ${label} (click for ${next})`);
      btn.setAttribute("aria-label", `Theme: ${label}. Switch to ${next}`);
    });
  }

  function set(mode) {
    const next = MODES.includes(mode) ? mode : "system";
    try {
      window.localStorage.setItem(KEY, next);
    } catch { // swallowed-ok
      // Storage can be unavailable, as in private browsing.
    }
    apply(next);
    window.dispatchEvent(new CustomEvent("alexandria-theme-change", { detail: next }));
    return next;
  }

  function cycle() {
    const cur = read();
    return set(MODES[(MODES.indexOf(cur) + 1) % MODES.length]);
  }

  // Apply immediately before body paints to avoid flash of wrong theme.
  apply(read());

  document.addEventListener("DOMContentLoaded", () => {
    syncButtons(read());
  });

  document.addEventListener("click", (e) => {
    const btn = e.target && e.target.closest ? e.target.closest("[data-theme-toggle]") : null;
    if (btn) {
      e.preventDefault();
      cycle();
    }
  });

  window.AlexandriaTheme = { get: read, set, cycle, modes: MODES, icons: ICONS, labels: LABELS };
})();
