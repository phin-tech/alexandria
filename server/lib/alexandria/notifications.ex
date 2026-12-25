defmodule Alexandria.Notifications do
  @moduledoc """
  In-app notifications, `@agent` / `@email` mention parsing, and optional
  outbound webhook delivery for document events (comments, review decisions,
  agent requests, proposal incorporations, restores).
  """

  import Ecto.Query

  require Logger

  alias Alexandria.Accounts.User
  alias Alexandria.Documents.{Document, DocumentCollaborator, Notification}
  alias Alexandria.Repo

  def list_for_user(%User{id: uid}, opts \\ []) do
    limit = Keyword.get(opts, :limit, 50)
    unread_only = Keyword.get(opts, :unread_only, false)

    base =
      from n in Notification,
        where: n.user_id == ^uid,
        order_by: [desc: n.inserted_at],
        limit: ^limit

    query = if unread_only, do: from(n in base, where: is_nil(n.read_at)), else: base
    Repo.all(query)
  end

  def unread_count(nil), do: 0

  def unread_count(%User{id: uid}) do
    from(n in Notification,
      where: n.user_id == ^uid and is_nil(n.read_at),
      select: count(n.id)
    )
    |> Repo.one()
  end

  def mark_read(%User{id: uid}, id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} ->
        from(n in Notification, where: n.id == ^uuid and n.user_id == ^uid)
        |> Repo.update_all(set: [read_at: DateTime.utc_now()])

        :ok

      :error ->
        :ok
    end
  end

  def mark_all_read(%User{id: uid}) do
    from(n in Notification, where: n.user_id == ^uid and is_nil(n.read_at))
    |> Repo.update_all(set: [read_at: DateTime.utc_now()])

    :ok
  end

  @doc """
  Detects `@agent` requests inside annotation or comment text.
  """
  def agent_mention?(text) when is_binary(text) do
    Regex.match?(~r/(?:^|\s)@agent\b/i, text)
  end

  def agent_mention?(_), do: false

  @doc """
  Notifies document owner & collaborators (excluding actor) and fires any
  configured document webhook asynchronously.
  """
  def notify_document_event(%Document{} = doc, actor, kind, title, body, opts \\ []) do
    actor_id = case actor do
      %User{id: id} -> id
      _ -> nil
    end

    actor_name = case actor do
      %User{name: n, email: e} -> n || e
      _ -> "System"
    end

    href = Keyword.get(opts, :href, "/documents/#{doc.slug || doc.id}")
    now = DateTime.utc_now()

    recipient_ids =
      ([doc.owner_id] ++ collaborator_user_ids(doc.id))
      |> Enum.reject(&is_nil/1)
      |> Enum.reject(&(&1 == actor_id))
      |> Enum.uniq()

    Enum.each(recipient_ids, fn uid ->
      %Notification{}
      |> Notification.changeset(%{
        user_id: uid,
        document_id: doc.id,
        kind: to_string(kind),
        title: String.slice(title, 0, 200),
        body: if(is_binary(body), do: String.slice(body, 0, 1000)),
        actor_name: actor_name,
        href: href,
        inserted_at: now
      })
      |> Repo.insert()
    end)

    if is_binary(doc.webhook_url) and doc.webhook_url != "" do
      dispatch_webhook(doc.webhook_url, %{
        event: to_string(kind),
        document_id: doc.id,
        slug: doc.slug,
        title: doc.title,
        summary: title,
        body: body,
        actor: actor_name,
        href: href,
        timestamp: DateTime.to_iso8601(now)
      })
    end

    :ok
  end

  @doc """
  Validates webhook URLs to prevent non-HTTP schemes.
  """
  def valid_webhook_url?(nil), do: true
  def valid_webhook_url?(""), do: true

  def valid_webhook_url?(url) when is_binary(url) do
    case URI.parse(String.trim(url)) do
      %URI{scheme: "https", host: host} when is_binary(host) and host != "" -> true
      %URI{scheme: "http", host: host} when host in ["localhost", "127.0.0.1"] -> true
      _ -> false
    end
  end

  def valid_webhook_url?(_), do: false

  defp collaborator_user_ids(doc_id) do
    from(c in DocumentCollaborator, where: c.document_id == ^doc_id, select: c.user_id)
    |> Repo.all()
  end

  defp dispatch_webhook(url, payload) do
    if valid_webhook_url?(url) do
      Task.start(fn ->
        try do
          {:ok, _} = Application.ensure_all_started(:inets)
          {:ok, _} = Application.ensure_all_started(:ssl)
          body = Jason.encode!(payload)
          req = {String.to_charlist(url), [{~c"content-type", ~c"application/json"}], ~c"application/json", body}

          case :httpc.request(:post, req, [{:timeout, 4_000}, {:connect_timeout, 2_000}], []) do
            {:ok, {{_, status, _}, _, _}} when status in 200..299 -> :ok
            {:ok, {{_, status, _}, _, _}} -> log_webhook_failure(url, "HTTP #{status}")
            {:error, reason} -> log_webhook_failure(url, inspect(reason))
          end
        rescue
          error -> log_webhook_failure(url, Exception.message(error))
        catch
          kind, reason -> log_webhook_failure(url, inspect({kind, reason}))
        end
      end)
    end
  end

  # Only the host: webhook URLs often carry a secret in their path.
  defp log_webhook_failure(url, reason) do
    Logger.warning("Webhook to #{URI.parse(url).host} failed: #{reason}")
  end
end
