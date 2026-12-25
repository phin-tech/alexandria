defmodule Alexandria.Test.FakeIdP do
  @moduledoc """
  An OIDC provider for tests. It is an Assent HTTP adapter that answers the token
  and JWKS requests, signing whatever claims `put_claims/1` was last given.
  """

  @behaviour Assent.HTTPAdapter

  alias Assent.HTTPAdapter.HTTPResponse

  def provider(id, issuer, name) do
    [
      id: id,
      issuer: issuer,
      client_id: "client-#{id}",
      client_secret: "secret",
      redirect_uri: "http://localhost/auth/oidc/#{id}/callback",
      provider_name: name,
      http_adapter: __MODULE__,
      openid_configuration: %{
        "issuer" => issuer,
        "authorization_endpoint" => issuer <> "/authorize",
        "token_endpoint" => issuer <> "/token",
        "jwks_uri" => issuer <> "/jwks"
      }
    ]
  end

  def put_claims(claims), do: Process.put(__MODULE__, claims)

  @impl true
  def request(:post, _url, _body, _headers, _opts) do
    now = System.system_time(:second)
    claims = Map.merge(%{"iat" => now, "exp" => now + 60}, Process.get(__MODULE__))
    header = %{"alg" => "RS256", "typ" => "JWT", "kid" => "test"}
    input = encode(Jason.encode!(header)) <> "." <> encode(Jason.encode!(claims))
    id_token = input <> "." <> encode(:public_key.sign(input, :sha256, key()))
    json(%{"access_token" => "access", "token_type" => "Bearer", "id_token" => id_token})
  end

  def request(:get, _url, _body, _headers, _opts) do
    key = key()
    n = key |> elem(2) |> :binary.encode_unsigned() |> encode()
    e = key |> elem(3) |> :binary.encode_unsigned() |> encode()
    json(%{"keys" => [%{"kty" => "RSA", "kid" => "test", "alg" => "RS256", "use" => "sig", "n" => n, "e" => e}]})
  end

  defp key do
    with nil <- :persistent_term.get(__MODULE__, nil) do
      key = :public_key.generate_key({:rsa, 2048, 65_537})
      :persistent_term.put(__MODULE__, key)
      key
    end
  end

  defp json(body) do
    {:ok, %HTTPResponse{status: 200, headers: [{"content-type", "application/json"}], body: Jason.encode!(body)}}
  end

  defp encode(bin), do: Base.url_encode64(bin, padding: false)
end
