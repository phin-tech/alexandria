defmodule AlexandriaWeb.CollabChannel do
  @moduledoc """
  Role-enforced Phoenix Channel speaking the exact `y-phoenix-channel 0.3.0`
  wire protocol (`"yjs_sync"`, `"yjs"`, binary ArrayBuffer frames).

  Topic: `"doc:<doc_id_or_slug>:collab"`, or `"doc:<doc_id>@<revision>:collab"`
  once a draft has been discarded (see `Alexandria.YDoc.collab_topic/2`).

  RBAC rules enforced per frame:
  - `join`: requires `Documents.can_read?(user, doc)`
  - `yjs_sync` / `sync_step1` / `query_awareness`: any authorized reader
  - `sync_step2` / `sync_update`: ONLY `author` or `editor` (`Documents.can_edit?`)
  - `awareness`: `author`, `editor`, or `commenter` (`Documents.can_comment?`)
  - Max binary frame size: 1 MiB (`Alexandria.YDoc.max_frame_bytes/0`)
  """

  use Phoenix.Channel

  alias Alexandria.{Documents, YDoc}

  @max_frame_bytes 1_048_576

  @impl true
  def join("doc:" <> rest, _params, socket) do
    with {:ok, doc_id_or_slug, revision} <- extract_doc_ref(rest),
         {:ok, doc, role} <- Documents.authorize_role(socket.assigns[:current_user], doc_id_or_slug, :read),
         {:ok, %{revision: ^revision}} <- YDoc.draft_status(doc) do
      Phoenix.PubSub.subscribe(Alexandria.PubSub, Documents.access_topic(doc.id))
      socket = socket |> assign(:doc_id, doc.id) |> assign(:revision, revision) |> assign_access(doc, role)
      %{can_edit: can_edit, can_comment: can_comment} = socket.assigns

      {:ok, %{doc_id: doc.id, role: Documents.role_name(role), can_edit: can_edit, can_comment: can_comment}, socket}
    else
      {:error, :not_found} -> {:error, %{reason: "not_found"}}
      {:error, :forbidden} -> {:error, %{reason: "forbidden"}}
      {:error, :unauthorized} -> {:error, %{reason: "unauthorized"}}
      {:error, _} -> {:error, %{reason: "unavailable"}}
      {:ok, %{revision: _other}} -> {:error, %{reason: "stale_draft"}}
    end
  end

  def join(_topic, _params, _socket), do: {:error, %{reason: "invalid_topic"}}

  @impl true
  def handle_in("yjs_sync", {:binary, bin}, socket) when is_binary(bin) do
    cond do
      byte_size(bin) > @max_frame_bytes ->
        {:reply, {:error, %{reason: "payload_too_large"}}, socket}

      true ->
        case Yex.Sync.message_decode(bin) do
          {:ok, {:sync, {:sync_step1, sv}}} ->
            push_sync_step2(socket, sv)

            if socket.assigns.can_edit do
              push_server_sync_step1(socket)
            end

            push_current_awareness(socket)
            {:noreply, socket}

          _ ->
            {:reply, {:error, %{reason: "invalid_message"}}, socket}
        end
    end
  end

  def handle_in("yjs_sync", _payload, socket) do
    {:reply, {:error, %{reason: "invalid_message"}}, socket}
  end

  @impl true
  def handle_in("yjs", {:binary, bin}, socket) when is_binary(bin) do
    if byte_size(bin) > @max_frame_bytes do
      {:reply, {:error, %{reason: "payload_too_large"}}, socket}
    else
      handle_yjs_frame(bin, socket)
    end
  end

  def handle_in("yjs", _payload, socket) do
    {:reply, {:error, %{reason: "invalid_message"}}, socket}
  end

  # Collaborators or visibility changed: re-evaluate the role this channel holds.
  @impl true
  def handle_info(:document_access_changed, socket) do
    case Documents.authorize_role(socket.assigns[:current_user], socket.assigns.doc_id, :read) do
      {:ok, doc, role} -> {:noreply, assign_access(socket, doc, role)}
      {:error, _} -> {:stop, {:shutdown, :access_revoked}, socket}
    end
  end

  def handle_info(:draft_reset, socket), do: {:stop, {:shutdown, :draft_reset}, socket}

  @impl true
  def terminate(_reason, socket) do
    if doc_id = socket.assigns[:doc_id] do
      YDoc.unregister_awareness(doc_id, self())
    end

    :ok
  end

  # ---------------------------------------------------------------------------
  # Private helpers
  # ---------------------------------------------------------------------------

  defp assign_access(socket, doc, role) do
    user = socket.assigns[:current_user]

    socket
    |> assign(:role, role)
    |> assign(:can_edit, Documents.can_edit?(user, doc))
    |> assign(:can_comment, Documents.can_comment?(user, doc))
  end

  defp handle_yjs_frame(bin, socket) do
    case Yex.Sync.message_decode(bin) do
      {:ok, {:sync, {:sync_step1, sv}}} ->
        push_sync_step2(socket, sv)
        {:noreply, socket}

      {:ok, {:sync, {:sync_step2, update_bin}}} ->
        handle_doc_update(update_bin, bin, socket)

      {:ok, {:sync, {:sync_update, update_bin}}} ->
        handle_doc_update(update_bin, bin, socket)

      {:ok, {:awareness, aw_bin}} ->
        handle_awareness(aw_bin, bin, socket)

      {:ok, :query_awareness} ->
        push_current_awareness(socket)
        {:noreply, socket}

      _ ->
        {:reply, {:error, %{reason: "invalid_message"}}, socket}
    end
  end

  defp handle_doc_update(update_bin, raw_frame, socket) do
    if not socket.assigns.can_edit do
      {:reply, {:error, %{reason: "forbidden"}}, socket}
    else
      case YDoc.apply_client_update(
             socket.assigns.doc_id,
             update_bin,
             socket.assigns[:current_user],
             socket.assigns.revision
           ) do
        :ok ->
          broadcast_from!(socket, "yjs", {:binary, raw_frame})
          {:noreply, socket}

        {:error, :payload_too_large} ->
          {:reply, {:error, %{reason: "payload_too_large"}}, socket}

        {:error, :stale_draft} ->
          {:reply, {:error, %{reason: "stale_draft"}}, socket}

        {:error, {:invalid_update, _}} ->
          {:reply, {:error, %{reason: "invalid_update"}}, socket}

        {:error, _} ->
          {:reply, {:error, %{reason: "server_error"}}, socket}
      end
    end
  end

  defp handle_awareness(aw_bin, raw_frame, socket) do
    if not socket.assigns.can_comment do
      {:reply, {:error, %{reason: "forbidden"}}, socket}
    else
      case YDoc.apply_awareness_update(socket.assigns.doc_id, aw_bin, self(), socket.topic) do
        :ok ->
          broadcast_from!(socket, "yjs", {:binary, raw_frame})
          {:noreply, socket}

        {:error, :payload_too_large} ->
          {:reply, {:error, %{reason: "payload_too_large"}}, socket}

        {:error, {:invalid_awareness, _}} ->
          {:reply, {:error, %{reason: "invalid_awareness"}}, socket}

        {:error, _} ->
          {:reply, {:error, %{reason: "server_error"}}, socket}
      end
    end
  end

  defp push_sync_step2(socket, state_vector) do
    with {:ok, diff} <- YDoc.encode_diff(socket.assigns.doc_id, state_vector),
         {:ok, reply} <- Yex.Sync.message_encode({:sync, {:sync_step2, diff}}) do
      push(socket, "yjs", {:binary, reply})
    else
      _ -> :ok
    end
  end

  defp push_server_sync_step1(socket) do
    with {:ok, sv} <- YDoc.encode_state_vector(socket.assigns.doc_id),
         {:ok, frame} <- Yex.Sync.message_encode({:sync, {:sync_step1, sv}}) do
      push(socket, "yjs", {:binary, frame})
    else
      _ -> :ok
    end
  end

  defp push_current_awareness(socket) do
    with {:ok, aw_bin} when is_binary(aw_bin) <- YDoc.encode_awareness_update(socket.assigns.doc_id),
         {:ok, frame} <- Yex.Sync.message_encode({:awareness, aw_bin}) do
      push(socket, "yjs", {:binary, frame})
    else
      _ -> :ok
    end
  end

  defp extract_doc_ref(rest) when is_binary(rest) do
    if String.ends_with?(rest, ":collab") do
      {doc_ref, revision} =
        case rest |> String.trim_trailing(":collab") |> String.split("@", parts: 2) do
          [ref, revision] -> {ref, Integer.parse(revision)}
          [ref] -> {ref, {0, ""}}
        end

      with true <- doc_ref != "" and not String.contains?(doc_ref, ":"),
           {revision, ""} <- revision do
        {:ok, doc_ref, revision}
      else
        _ -> {:error, :not_found}
      end
    else
      {:error, :not_found}
    end
  end
end
