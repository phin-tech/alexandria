defmodule Alexandria.Accounts.OIDC do
  @moduledoc """
  Thin configuration and integration wrapper around `Assent.Strategy.OIDC`
  supporting Okta, Microsoft Entra ID, Google Workspace, and Keycloak.

  All OAuth 2.0 / OIDC protocol mechanics — discovery, PKCE (`S256`), `state`,
  `nonce`, token exchange, and ID token verification — are delegated to `assent`.

  Local email/password authentication remains the default when OIDC environment
  variables are unset (`providers/0 == []`).
  """

  alias Assent.Strategy.OIDC, as: AssentOIDC

  @type config :: keyword()

  @default_id "default"

  @doc """
  Every usable provider: the one from `OIDC_*`, whose id is `"default"`, then
  those listed in `OIDC_PROVIDERS`.
  """
  @spec providers() :: [config()]
  def providers do
    default = Application.get_env(:alexandria, :oidc, [])
    extra = Application.get_env(:alexandria, :oidc_providers, [])

    Enum.filter([Keyword.put(default, :id, @default_id) | extra], &enabled?/1)
  end

  @doc "Returns the usable provider with this id, or `nil`."
  @spec provider(String.t()) :: config() | nil
  def provider(id \\ @default_id), do: Enum.find(providers(), &(&1[:id] == id))

  @doc "Returns the display name for a stored issuer, or the issuer if it is no longer configured."
  @spec issuer_name(String.t()) :: String.t()
  def issuer_name(issuer) do
    case Enum.find(providers(), &(&1[:issuer] == issuer)) do
      nil -> issuer
      cfg -> provider_name(cfg)
    end
  end

  @spec provider_name(config()) :: String.t()
  def provider_name(cfg), do: Keyword.get(cfg, :provider_name) || "SSO"

  @doc """
  Returns true when `issuer`, `client_id`, and `redirect_uri` are configured.
  """
  @spec enabled?(config()) :: boolean()
  def enabled?(cfg) do
    present?(Keyword.get(cfg, :issuer)) and
      present?(Keyword.get(cfg, :client_id)) and
      present?(Keyword.get(cfg, :redirect_uri))
  end

  @doc """
  Returns public, secret-free OIDC configuration for the UI and `/api/v1/auth/oidc/config`.

  The top-level fields describe the first provider, for clients that predate
  `providers`.
  """
  @spec public_config() :: map()
  def public_config do
    providers = providers()

    providers
    |> List.first([])
    |> public_config()
    |> Map.put(
      :providers,
      Enum.map(providers, &%{id: &1[:id], name: provider_name(&1), login_url: login_url(&1)})
    )
  end

  @spec public_config(config()) :: map()
  def public_config(cfg) do
    provider_name = provider_name(cfg)

    if enabled?(cfg) do
      %{
        enabled: true,
        provider_name: provider_name,
        login_url: login_url(cfg)
      }
    else
      %{
        enabled: false,
        provider_name: provider_name,
        login_url: nil
      }
    end
  end

  @doc """
  Builds the keyword configuration list passed to `Assent.Strategy.OIDC`.
  """
  @spec assent_config(config()) :: {:ok, keyword()} | {:error, :oidc_not_configured}
  def assent_config(cfg) do
    if enabled?(cfg) do
      client_secret = Keyword.get(cfg, :client_secret)
      scopes = Keyword.get(cfg, :scopes) || "openid profile email"

      base = [
        base_url: Keyword.fetch!(cfg, :issuer),
        client_id: Keyword.fetch!(cfg, :client_id),
        redirect_uri: Keyword.fetch!(cfg, :redirect_uri),
        authorization_params: [scope: scopes],
        code_verifier: true,
        nonce: true,
        state: true
      ]

      full =
        if present?(client_secret) do
          Keyword.put(base, :client_secret, client_secret)
        else
          Keyword.put(base, :client_authentication_method, :none)
        end

      # Allow injecting extra Assent options in tests (e.g. :openid_configuration, :http_adapter)
      extras = Keyword.take(cfg, [:openid_configuration, :openid_configuration_uri, :http_adapter, :jwt_adapter])
      {:ok, Keyword.merge(full, extras)}
    else
      {:error, :oidc_not_configured}
    end
  end

  @doc """
  Starts an OIDC Authorization Code + PKCE login flow via `Assent.Strategy.OIDC.authorize_url/1`.
  """
  @spec authorize_url(config()) ::
          {:ok, %{url: String.t(), session_params: map()}} | {:error, term()}
  def authorize_url(cfg) do
    with {:ok, acfg} <- assent_config(cfg) do
      AssentOIDC.authorize_url(acfg)
    end
  end

  @doc """
  Completes an OIDC callback via `Assent.Strategy.OIDC.callback/2`, verifying
  `state`, `nonce`, PKCE `code_verifier`, and the ID token.
  """
  @spec callback(map(), map(), config()) :: {:ok, %{user: map(), token: map()}} | {:error, term()}
  def callback(params, session_params, cfg)
      when is_map(params) and is_map(session_params) do
    with {:ok, acfg} <- assent_config(cfg) do
      acfg
      |> Keyword.put(:session_params, session_params)
      |> AssentOIDC.callback(params)
    end
  end

  defp login_url(cfg) do
    case Keyword.get(cfg, :id, @default_id) do
      @default_id -> "/auth/oidc/login"
      id -> "/auth/oidc/#{id}/login"
    end
  end

  defp present?(val) when is_binary(val), do: String.trim(val) != ""
  defp present?(_), do: false
end
