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
      |> send_resp(:ok, html_bytes)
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
end
