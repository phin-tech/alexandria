(() => {
  const csrfToken = document
    .querySelector("meta[name='csrf-token']")
    ?.getAttribute("content");

  if (!window.Phoenix || !window.LiveView) {
    console.error("Phoenix LiveView client scripts failed to load.");
    return;
  }

  const liveSocket = new window.LiveView.LiveSocket("/live", window.Phoenix.Socket, {
    params: { _csrf_token: csrfToken },
    longPollFallbackMs: 2500,
  });

  liveSocket.connect();
  window.liveSocket = liveSocket;
})();
