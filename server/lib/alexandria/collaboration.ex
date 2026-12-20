defmodule Alexandria.Collaboration do
  @moduledoc """
  Public context for V3 collaborative working drafts powered by `Grove.Tree`,
  `Phoenix.PubSub`, and `Phoenix.Presence`.
  """

  alias Alexandria.Accounts.User
  alias Alexandria.Collaboration.Room
  alias Alexandria.Documents
  alias Alexandria.Documents.Document

  def topic(%Document{id: doc_id}), do: Room.topic(doc_id)
  def topic(doc_id) when is_binary(doc_id), do: Room.topic(doc_id)

  def ensure_room(%Document{id: doc_id}) do
    case Registry.lookup(Alexandria.Collaboration.RoomRegistry, doc_id) do
      [{pid, _}] ->
        {:ok, pid}

      [] ->
        case DynamicSupervisor.start_child(
               Alexandria.Collaboration.RoomSupervisor,
               {Room, doc_id}
             ) do
          {:ok, pid} -> {:ok, pid}
          {:error, {:already_started, pid}} -> {:ok, pid}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  def get_draft(user_or_nil, %Document{} = doc) do
    if Documents.can_read?(user_or_nil, doc) do
      with {:ok, _pid} <- ensure_room(doc),
           {:ok, snap} <- Room.get_snapshot(doc.id) do
        {:ok, Map.put(snap, :presence, list_presence(doc))}
      end
    else
      {:error, :forbidden}
    end
  end

  def apply_op(%User{} = user, %Document{} = doc, op, meta \\ %{}) when is_map(op) do
    if Documents.can_edit?(user, doc) do
      with {:ok, _pid} <- ensure_room(doc),
           {:ok, snap} <- Room.apply_op(doc.id, user, op, meta) do
        {:ok, Map.put(snap, :presence, list_presence(doc))}
      end
    else
      {:error, :forbidden}
    end
  end

  def reset_from_latest(%User{} = user, %Document{} = doc) do
    if Documents.can_edit?(user, doc) do
      with {:ok, _pid} <- ensure_room(doc) do
        Room.reset_from_latest(doc.id, user)
      end
    else
      {:error, :forbidden}
    end
  end

  def publish_draft(%User{} = user, %Document{} = doc, opts \\ %{}) do
    if Documents.can_edit?(user, doc) do
      with {:ok, _pid} <- ensure_room(doc) do
        Room.publish(doc.id, user, opts)
      end
    else
      {:error, :forbidden}
    end
  end

  def list_presence(%Document{id: doc_id}) do
    topic(doc_id)
    |> AlexandriaWeb.Presence.list()
    |> Enum.map(fn {key, %{metas: [first | _]}} ->
      %{
        "key" => key,
        "name" => first[:name] || first["name"] || "Collaborator",
        "kind" => first[:kind] || first["kind"] || "human",
        "role" => first[:role] || first["role"] || "editor",
        "focused_node" => first[:focused_node] || first["focused_node"]
      }
    end)
  rescue
    _ -> []
  end
end
