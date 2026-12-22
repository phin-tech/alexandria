defmodule AlexandriaWeb.Plugs.RateLimit do
  @moduledoc """
  Limits how often one client may call an expensive or guessable endpoint, for
  example `plug AlexandriaWeb.Plugs.RateLimit, :sign_in when action == :create`.

  Signed-in users are counted per account and everyone else per IP address.
  Sign-in and registration are always counted per IP address.

  Behind a reverse proxy, set `CLIENT_IP_HEADER` to the header the proxy puts
  the visitor's address in (`cf-connecting-ip` for Cloudflare). Without it all
  visitors share the proxy's address, and so share one limit. Only name a header
  that the proxy overwrites, or clients can choose their own address.
  """

  import Plug.Conn

  @minute :timer.minutes(1)
  @hour :timer.hours(1)

  # name => {window, requests per window, counted by}
  @limits %{
    sign_in: {@minute, 10, :ip},
    register: {@hour, 20, :ip},
    client_registration: {@hour, 60, :ip},
    validate: {@minute, 60, :user},
    diagram: {@minute, 240, :user}
  }

  def init(name) when is_map_key(@limits, name), do: name

  def call(conn, name) do
    {window, limit, by} = Map.fetch!(@limits, name)

    with true <- Application.get_env(:alexandria, :rate_limits, true),
         {:deny, retry_ms} <- Alexandria.RateLimit.hit({name, client(conn, by)}, window, limit) do
      seconds = max(ceil(retry_ms / 1000), 1)

      conn
      |> put_resp_header("retry-after", Integer.to_string(seconds))
      |> put_status(:too_many_requests)
      |> refuse("Too many requests. Try again in #{seconds} seconds.")
      |> halt()
    else
      _ -> conn
    end
  end

  # Browser forms get plain text, API callers get the usual error shape.
  defp refuse(conn, message) do
    if conn.private[:phoenix_format] == "html" do
      Phoenix.Controller.text(conn, message)
    else
      Phoenix.Controller.json(conn, %{error: "rate_limited", message: message})
    end
  end

  defp client(%{assigns: %{current_user: %{id: id}}}, :user), do: {:user, id}
  defp client(conn, _by), do: {:ip, client_ip(conn)}

  defp client_ip(conn) do
    with header when is_binary(header) <- Application.get_env(:alexandria, :client_ip_header),
         [value | _] <- get_req_header(conn, header),
         {:ok, ip} <- value |> String.trim() |> String.to_charlist() |> :inet.parse_strict_address() do
      network(ip)
    else
      _ -> network(conn.remote_ip)
    end
  end

  # One IPv6 customer usually controls a whole /64.
  defp network({a, b, c, d, _, _, _, _}), do: {a, b, c, d}
  defp network(ip), do: ip
end
