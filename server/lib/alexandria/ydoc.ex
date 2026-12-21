defmodule Alexandria.YDoc do
  @moduledoc """
  Public facade for collaborative Yjs rooms backed by `Alexandria.YDocRoom`
  and `y_ex`.
  """

  alias Alexandria.Documents.Document
  alias Alexandria.YDocRoom

  def max_frame_bytes, do: YDocRoom.max_frame_bytes()
  def compact_threshold, do: YDocRoom.compact_threshold()

  def topic(%Document{id: doc_id}), do: "doc:#{doc_id}:annotations"
  def topic(doc_id) when is_binary(doc_id), do: "doc:#{doc_id}:annotations"

  def ensure_room(%Document{id: doc_id}), do: ensure_room(doc_id)

  def ensure_room(doc_id) when is_binary(doc_id) do
    case Registry.lookup(Alexandria.YDocRegistry, doc_id) do
      [{pid, _}] ->
        if Process.alive?(pid) do
          {:ok, pid}
        else
          start_room(doc_id)
        end

      [] ->
        start_room(doc_id)
    end
  end

  defp start_room(doc_id) do
    case DynamicSupervisor.start_child(
           Alexandria.YDocSupervisor,
           {YDocRoom, doc_id}
         ) do
      {:ok, pid} -> {:ok, pid}
      {:error, {:already_started, pid}} -> {:ok, pid}
      {:error, reason} -> {:error, reason}
    end
  end

  def get_doc(doc_or_id) do
    with {:ok, _pid} <- ensure_room(doc_or_id) do
      YDocRoom.get_doc(resolve_id(doc_or_id))
    end
  end

  def encode_state_vector(doc_or_id) do
    with {:ok, _pid} <- ensure_room(doc_or_id) do
      YDocRoom.encode_state_vector(resolve_id(doc_or_id))
    end
  end

  def encode_state_as_update(doc_or_id) do
    with {:ok, _pid} <- ensure_room(doc_or_id) do
      YDocRoom.encode_state_as_update(resolve_id(doc_or_id))
    end
  end

  def encode_diff(doc_or_id, state_vector) when is_binary(state_vector) do
    with {:ok, _pid} <- ensure_room(doc_or_id) do
      YDocRoom.encode_diff(resolve_id(doc_or_id), state_vector)
    end
  end

  def apply_client_update(doc_or_id, update_bin, author \\ nil) when is_binary(update_bin) do
    with {:ok, _pid} <- ensure_room(doc_or_id) do
      YDocRoom.apply_client_update(resolve_id(doc_or_id), update_bin, author)
    end
  end

  def apply_awareness_update(doc_or_id, awareness_bin, socket_pid, topic \\ nil)
      when is_binary(awareness_bin) and is_pid(socket_pid) do
    with {:ok, _pid} <- ensure_room(doc_or_id) do
      YDocRoom.apply_awareness_update(resolve_id(doc_or_id), awareness_bin, socket_pid, topic)
    end
  end

  def encode_awareness_update(doc_or_id) do
    with {:ok, _pid} <- ensure_room(doc_or_id) do
      YDocRoom.encode_awareness_update(resolve_id(doc_or_id))
    end
  end

  def unregister_awareness(doc_or_id, socket_pid) when is_pid(socket_pid) do
    case Registry.lookup(Alexandria.YDocRegistry, resolve_id(doc_or_id)) do
      [{_pid, _}] -> YDocRoom.unregister_awareness(resolve_id(doc_or_id), socket_pid)
      [] -> :ok
    end
  end

  def compact(doc_or_id) do
    with {:ok, _pid} <- ensure_room(doc_or_id) do
      YDocRoom.compact(resolve_id(doc_or_id))
    end
  end

  def apply_agent_edit(doc_or_id, edit, author \\ nil) when is_map(edit) do
    with {:ok, _pid} <- ensure_room(doc_or_id) do
      YDocRoom.apply_agent_edit(resolve_id(doc_or_id), edit, author)
    end
  end

  def stats(doc_or_id) do
    with {:ok, _pid} <- ensure_room(doc_or_id) do
      YDocRoom.stats(resolve_id(doc_or_id))
    end
  end

  defp resolve_id(%Document{id: id}), do: id
  defp resolve_id(id) when is_binary(id), do: id
end
