defmodule Alexandria.Sandbox do
  @moduledoc """
  Capability token signing and URL generation for the isolated interactive HTML
  report sandbox origin.

  Interactive HTML reports (e.g., self-contained Quarto/Plotly/Observable notebooks)
  execute inside `<iframe sandbox="allow-scripts allow-downloads">` on a separate
  origin with zero session cookies and zero access to `/api/v1/*`.
  """

  @salt "alexandria-html-sandbox-v1"
  @default_max_age 3600

  @doc """
  Signs a short-lived capability token scoped to a single immutable report version.
  """
  def sign_version_token(doc_id, version_num) when is_binary(doc_id) and is_integer(version_num) do
    Phoenix.Token.sign(AlexandriaWeb.Endpoint, @salt, %{"d" => doc_id, "v" => version_num})
  end

  @doc """
  Verifies a sandbox capability token and returns `{:ok, %{doc_id: id, version: v}}`.
  """
  def verify_version_token(token, max_age \\ @default_max_age)

  def verify_version_token(token, max_age) when is_binary(token) do
    case Phoenix.Token.verify(AlexandriaWeb.Endpoint, @salt, token, max_age: max_age) do
      {:ok, %{"d" => doc_id, "v" => version}} when is_binary(doc_id) and is_integer(version) ->
        {:ok, %{doc_id: doc_id, version: version}}

      {:error, :expired} ->
        {:error, :expired}

      _ ->
        {:error, :invalid}
    end
  end

  def verify_version_token(_, _), do: {:error, :invalid}

  @doc """
  Builds the full sandbox URL for an immutable interactive HTML report version.
  """
  def report_url(doc_id, version_num) when is_binary(doc_id) and is_integer(version_num) do
    token = sign_version_token(doc_id, version_num)
    origin = sandbox_origin() |> String.trim_trailing("/")
    "#{origin}/sandbox/reports/#{token}"
  end

  @doc """
  Returns the configured sandbox origin (e.g. `http://127.0.0.1:4001` in dev or
  `https://sandbox.alexandria.example` in prod).
  """
  def sandbox_origin do
    Application.get_env(:alexandria, :sandbox_origin) || AlexandriaWeb.Endpoint.url()
  end

  @doc """
  Returns the space-separated `frame-ancestors` CSP source list allowing only
  the main Alexandria origin to embed sandboxed reports.
  """
  def frame_ancestors do
    configured = Application.get_env(:alexandria, :sandbox_frame_ancestors)

    if is_list(configured) and configured != [] do
      Enum.join(configured, " ")
    else
      AlexandriaWeb.Endpoint.url()
    end
  end
end
