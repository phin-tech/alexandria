defmodule Alexandria.YDocRoom do
  @moduledoc """
  Supervised per-document GenServer holding a live `Yex.Doc` and `Yex.Awareness`.

  On startup it hydrates from `document_drafts.ydoc_state` (when present) and
  replays any subsequent `document_ydoc_updates` rows. Client updates are
  validated by `Yex.apply_update/2`, appended to `document_ydoc_updates`, and
  compacted into `document_drafts.ydoc_state` every 50 updates (or on clean
  termination / explicit `compact/1`).

  `document_drafts.base_version` is the published version the draft builds on,
  and `revision` counts how often the draft was discarded and started over.
  """

  use GenServer
  require Logger
  import Ecto.Query

  alias Alexandria.Accounts.User
  alias Alexandria.Collaboration.{DocumentDraft, DocumentYDocUpdate}
  alias Alexandria.{Documents, Repo}

  @max_frame_bytes 1_048_576
  @compact_threshold 50
  @compact_debounce_ms 250

  def max_frame_bytes, do: @max_frame_bytes
  def compact_threshold, do: @compact_threshold

  def start_link(doc_id) do
    GenServer.start_link(__MODULE__, doc_id, name: via(doc_id))
  end

  def via(doc_id), do: {:via, Registry, {Alexandria.YDocRegistry, doc_id}}

  def get_doc(doc_id), do: GenServer.call(via(doc_id), :get_doc)
  def encode_state_vector(doc_id), do: GenServer.call(via(doc_id), :encode_state_vector)
  def encode_state_as_update(doc_id), do: GenServer.call(via(doc_id), :encode_state_as_update)

  def encode_diff(doc_id, state_vector) when is_binary(state_vector) do
    GenServer.call(via(doc_id), {:encode_diff, state_vector})
  end

  def apply_client_update(doc_id, update_bin, author \\ nil, revision \\ nil) when is_binary(update_bin) do
    GenServer.call(via(doc_id), {:apply_client_update, update_bin, author, revision})
  end

  def draft_status(doc_id, latest_version), do: GenServer.call(via(doc_id), {:draft_status, latest_version})
  def mark_published(doc_id, version), do: GenServer.call(via(doc_id), {:mark_published, version})
  def reset_draft(doc_id, revision), do: GenServer.call(via(doc_id), {:reset_draft, revision})

  def apply_awareness_update(doc_id, awareness_bin, socket_pid, topic \\ nil)
      when is_binary(awareness_bin) and is_pid(socket_pid) do
    GenServer.call(via(doc_id), {:apply_awareness_update, awareness_bin, socket_pid, topic})
  end

  def encode_awareness_update(doc_id) do
    GenServer.call(via(doc_id), :encode_awareness_update)
  end

  def unregister_awareness(doc_id, socket_pid) when is_pid(socket_pid) do
    GenServer.call(via(doc_id), {:unregister_awareness, socket_pid})
  end

  def compact(doc_id), do: GenServer.call(via(doc_id), :compact)

  def apply_agent_edit(doc_id, edit, author \\ nil) when is_map(edit) do
    GenServer.call(via(doc_id), {:apply_agent_edit, edit, author})
  end

  def stats(doc_id), do: GenServer.call(via(doc_id), :stats)

  # ---------------------------------------------------------------------------
  # GenServer Callbacks
  # ---------------------------------------------------------------------------

  @impl true
  def init(doc_id) do
    Process.flag(:trap_exit, true)

    case Documents.get_document(doc_id) do
      nil ->
        {:stop, :not_found}

      doc ->
        {:ok, load_state(doc)}
    end
  end

  defp load_state(doc) do
    ydoc = Yex.Doc.new()
    {:ok, awareness} = Yex.Awareness.new(ydoc)
    # Clear the server's own implicit client state so only connected peers appear.
    :ok = Yex.Awareness.clean_local_state(awareness)
    awareness_sub = Yex.Awareness.monitor_update(awareness)

    {pending_ids, draft} = hydrate_doc(doc, ydoc)

    %{
      doc_id: doc.id,
      base_version: max((draft && draft.base_version) || doc.latest_version, 1),
      revision: (draft && draft.revision) || 0,
      has_content?: pending_ids != [] or (draft != nil and draft.ydoc_state not in [nil, ""]),
      ydoc: ydoc,
      awareness: awareness,
      awareness_sub: awareness_sub,
      pending_update_ids: pending_ids,
      update_count: length(pending_ids),
      compact_timer: nil,
      monitors: %{},
      socket_clients: %{},
      socket_topics: %{}
    }
  end

  @impl true
  def handle_call(:get_doc, _from, state) do
    {:reply, {:ok, state.ydoc}, state}
  end

  @impl true
  def handle_call({Yex.Doc, :run, fun}, _from, state) when is_function(fun, 0) do
    {:reply, fun.(), state}
  end

  @impl true
  def handle_call(:encode_state_vector, _from, state) do
    {:reply, Yex.encode_state_vector(state.ydoc), state}
  end

  @impl true
  def handle_call(:encode_state_as_update, _from, state) do
    {:reply, Yex.encode_state_as_update(state.ydoc), state}
  end

  @impl true
  def handle_call({:encode_diff, state_vector}, _from, state) do
    if byte_size(state_vector) > @max_frame_bytes do
      {:reply, {:error, :payload_too_large}, state}
    else
      {:reply, Yex.encode_state_as_update(state.ydoc, state_vector), state}
    end
  end

  @impl true
  def handle_call({:draft_status, latest_version}, _from, state) do
    {:reply,
     %{
       revision: state.revision,
       base_version: state.base_version,
       stale?: state.has_content? and state.base_version < latest_version
     }, state}
  end

  @impl true
  def handle_call({:mark_published, version}, _from, %{has_content?: true} = state) do
    {:reply, :ok, save_base_version(state, version)}
  end

  # Without content there is no draft; its base is set when content arrives.
  def handle_call({:mark_published, _version}, _from, state), do: {:reply, :ok, state}

  @impl true
  def handle_call({:reset_draft, revision}, _from, %{revision: current} = state) when revision != current do
    {:reply, {:error, :stale_draft}, state}
  end

  def handle_call({:reset_draft, revision}, _from, state) do
    state = cancel_compact_timer(state)
    doc = Documents.get_document(state.doc_id)

    {:ok, _} =
      Repo.transaction(fn ->
        Repo.delete_all(from(u in DocumentYDocUpdate, where: u.document_id == ^state.doc_id))
        put_draft!(state.doc_id, base_version: max(doc.latest_version, 1), revision: revision + 1, ydoc_state: nil)
      end)

    Yex.Awareness.demonitor_update(state.awareness_sub)
    Enum.each(state.monitors, fn {_pid, ref} -> Process.demonitor(ref, [:flush]) end)

    # Channels close their connection and open pages reload.
    Phoenix.PubSub.broadcast(Alexandria.PubSub, Documents.access_topic(state.doc_id), :draft_reset)
    Phoenix.PubSub.broadcast(Alexandria.PubSub, Alexandria.YDoc.topic(state.doc_id), {:draft_reset, state.doc_id})

    {:reply, :ok, load_state(doc)}
  end

  @impl true
  def handle_call({:apply_client_update, _bin, _author, revision}, _from, %{revision: current} = state)
      when revision not in [nil, current] do
    {:reply, {:error, :stale_draft}, state}
  end

  def handle_call({:apply_client_update, update_bin, author, _revision}, _from, state) do
    if byte_size(update_bin) > @max_frame_bytes do
      {:reply, {:error, :payload_too_large}, state}
    else
      author_id = extract_author_id(author)

      case Yex.apply_update(state.ydoc, update_bin) do
        :ok ->
          state = start_draft(state)
          now = DateTime.utc_now()

          case %DocumentYDocUpdate{}
               |> DocumentYDocUpdate.changeset(%{
                 document_id: state.doc_id,
                 update: update_bin,
                 author_id: author_id,
                 inserted_at: now
               })
               |> Repo.insert() do
            {:ok, row} ->
              new_state =
                %{
                  state
                  | pending_update_ids: [row.id | state.pending_update_ids],
                    update_count: state.update_count + 1
                }
                |> maybe_schedule_compact()

              {:reply, :ok, new_state}

            {:error, reason} ->
              Logger.warning("Failed to persist ydoc update for #{state.doc_id}: #{inspect(reason)}")
              {:reply, {:error, :persist_failed}, state}
          end

        {:error, reason} ->
          {:reply, {:error, {:invalid_update, reason}}, state}
      end
    end
  end

  @impl true
  def handle_call({:apply_awareness_update, awareness_bin, socket_pid, topic}, _from, state) do
    if byte_size(awareness_bin) > @max_frame_bytes do
      {:reply, {:error, :payload_too_large}, state}
    else
      state = ensure_monitored(state, socket_pid, topic)

      case Yex.Awareness.apply_update(state.awareness, awareness_bin, {:socket, socket_pid}) do
        :ok -> {:reply, :ok, state}
        {:error, reason} -> {:reply, {:error, {:invalid_awareness, reason}}, state}
      end
    end
  end

  @impl true
  def handle_call(:encode_awareness_update, _from, state) do
    case Yex.Awareness.get_client_ids(state.awareness) do
      [] -> {:reply, {:ok, nil}, state}
      _ids -> {:reply, Yex.Awareness.encode_update(state.awareness, nil), state}
    end
  end

  @impl true
  def handle_call({:unregister_awareness, socket_pid}, _from, state) do
    {:reply, :ok, drop_socket_awareness(state, socket_pid)}
  end

  @impl true
  def handle_call(:compact, _from, state) do
    state = cancel_compact_timer(state)

    case do_compact(state) do
      {:ok, new_state} -> {:reply, :ok, new_state}
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:apply_agent_edit, edit, author}, _from, state) do
    with {:ok, before_sv} <- Yex.encode_state_vector(state.ydoc),
         {:ok, result_meta} <- perform_agent_edit(state.ydoc, edit),
         {:ok, delta} <- Yex.encode_state_as_update(state.ydoc, before_sv) do
      state = start_draft(state)
      author_id = extract_author_id(author)
      now = DateTime.utc_now()

      case %DocumentYDocUpdate{}
           |> DocumentYDocUpdate.changeset(%{
             document_id: state.doc_id,
             update: delta,
             author_id: author_id,
             inserted_at: now
           })
           |> Repo.insert() do
        {:ok, row} ->
          case Yex.Sync.message_encode({:sync, {:sync_update, delta}}) do
            {:ok, frame} ->
              AlexandriaWeb.Endpoint.broadcast(Alexandria.YDoc.collab_topic(state.doc_id, state.revision), "yjs", {:binary, frame})

            _ ->
              :ok
          end

          new_state =
            %{
              state
              | pending_update_ids: [row.id | state.pending_update_ids],
                update_count: state.update_count + 1
            }
            |> maybe_schedule_compact()

          {:reply, {:ok, Map.put(result_meta, :update_bytes, byte_size(delta))}, new_state}

        {:error, reason} ->
          Logger.warning("Failed to persist agent ydoc edit for #{state.doc_id}: #{inspect(reason)}")
          {:reply, {:error, :persist_failed}, state}
      end
    else
      {:error, reason} -> {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call(:stats, _from, state) do
    {:reply,
     %{
       doc_id: state.doc_id,
       update_count: state.update_count,
       pending_update_ids: length(state.pending_update_ids),
       awareness_clients: Yex.Awareness.get_client_ids(state.awareness)
     }, state}
  end

  @impl true
  def handle_info(:compact, state) do
    state = %{state | compact_timer: nil}

    case do_compact(state) do
      {:ok, new_state} ->
        {:noreply, new_state}

      {:error, reason} ->
        Logger.warning("YDocRoom compaction failed for #{state.doc_id}: #{inspect(reason)}")
        {:noreply, state}
    end
  end

  @impl true
  def handle_info({:awareness_update, changes, {:socket, socket_pid}, _meta}, state) do
    if Map.has_key?(state.monitors, socket_pid) do
      existing = Map.get(state.socket_clients, socket_pid, MapSet.new())
      added = Map.get(changes, :added, [])
      updated = Map.get(changes, :updated, [])
      removed = Map.get(changes, :removed, [])

      next =
        existing
        |> MapSet.union(MapSet.new(added ++ updated))
        |> MapSet.difference(MapSet.new(removed))

      {:noreply, %{state | socket_clients: Map.put(state.socket_clients, socket_pid, next)}}
    else
      {:noreply, state}
    end
  end

  def handle_info({:awareness_update, _changes, _origin, _meta}, state) do
    {:noreply, state}
  end

  @impl true
  def handle_info({:DOWN, _ref, :process, pid, _reason}, state) do
    {:noreply, drop_socket_awareness(state, pid)}
  end

  @impl true
  def handle_info(_msg, state) do
    {:noreply, state}
  end

  @impl true
  def terminate(_reason, state) do
    state = cancel_compact_timer(state)

    if state.update_count > 0 do
      try do
        _ = do_compact(state)
      rescue
        e ->
          Logger.debug("YDocRoom terminate compaction skipped for #{state.doc_id}: #{Exception.message(e)}")
      catch
        _, _ -> :ok
      end
    end

    if state.awareness_sub do
      try do
        Yex.Awareness.demonitor_update(state.awareness_sub)
      catch
        _, _ -> :ok
      end
    end

    :ok
  end

  # ---------------------------------------------------------------------------
  # Hydration & Compaction
  # ---------------------------------------------------------------------------

  defp hydrate_doc(doc, ydoc) do
    draft = Repo.get_by(DocumentDraft, document_id: doc.id)

    if draft && is_binary(draft.ydoc_state) && byte_size(draft.ydoc_state) > 0 do
      case Yex.apply_update(ydoc, draft.ydoc_state) do
        :ok -> :ok
        {:error, reason} ->
          Logger.warning("Failed to apply stored ydoc_state for #{doc.id}: #{inspect(reason)}")
      end
    end

    updates =
      from(u in DocumentYDocUpdate,
        where: u.document_id == ^doc.id,
        order_by: [asc: u.inserted_at, asc: u.id],
        select: {u.id, u.update}
      )
      |> Repo.all()

    Enum.each(updates, fn {id, bin} ->
      case Yex.apply_update(ydoc, bin) do
        :ok -> :ok
        {:error, reason} ->
          Logger.warning("Skipping corrupt ydoc update #{id} for #{doc.id}: #{inspect(reason)}")
      end
    end)

    {Enum.map(updates, fn {id, _} -> id end), draft}
  end

  # The first content of a draft comes from the version that is latest right now.
  defp start_draft(%{has_content?: true} = state), do: state

  defp start_draft(state) do
    latest = Documents.get_document(state.doc_id).latest_version
    save_base_version(%{state | has_content?: true}, max(latest, 1))
  end

  defp save_base_version(state, version) do
    put_draft!(state.doc_id, base_version: version, revision: state.revision)
    %{state | base_version: version}
  end

  defp put_draft!(doc_id, fields) do
    (Repo.get_by(DocumentDraft, document_id: doc_id) || %DocumentDraft{document_id: doc_id})
    |> Ecto.Changeset.change(fields)
    |> Repo.insert_or_update!()
  end

  defp maybe_schedule_compact(%{compact_timer: ref} = state) when not is_nil(ref), do: state

  defp maybe_schedule_compact(%{update_count: count} = state) when count >= @compact_threshold do
    ref = Process.send_after(self(), :compact, @compact_debounce_ms)
    %{state | compact_timer: ref}
  end

  defp maybe_schedule_compact(state), do: state

  defp cancel_compact_timer(%{compact_timer: nil} = state), do: state

  defp cancel_compact_timer(%{compact_timer: ref} = state) do
    Process.cancel_timer(ref)
    %{state | compact_timer: nil}
  end

  defp do_compact(%{doc_id: doc_id, base_version: base_version, ydoc: ydoc, pending_update_ids: ids} = state) do
    with {:ok, snapshot_bin} <- Yex.encode_state_as_update(ydoc),
         {:ok, _} <-
           Repo.transaction(fn ->
             put_draft!(doc_id, base_version: base_version, revision: state.revision, ydoc_state: snapshot_bin)

             if ids != [] do
               from(u in DocumentYDocUpdate,
                 where: u.document_id == ^doc_id and u.id in ^ids
               )
               |> Repo.delete_all()
             end

             :ok
           end) do
      {:ok, %{state | pending_update_ids: [], update_count: 0}}
    else
      {:error, reason} -> {:error, reason}
    end
  end

  # ---------------------------------------------------------------------------
  # Awareness Tracking
  # ---------------------------------------------------------------------------

  defp ensure_monitored(state, socket_pid, topic) do
    state =
      if Map.has_key?(state.monitors, socket_pid) do
        state
      else
        ref = Process.monitor(socket_pid)
        %{state | monitors: Map.put(state.monitors, socket_pid, ref)}
      end

    if is_binary(topic) and topic != "" do
      existing = Map.get(state.socket_topics, socket_pid, MapSet.new())
      %{state | socket_topics: Map.put(state.socket_topics, socket_pid, MapSet.put(existing, topic))}
    else
      state
    end
  end

  defp drop_socket_awareness(state, socket_pid) do
    {ref, monitors} = Map.pop(state.monitors, socket_pid)
    if ref, do: Process.demonitor(ref, [:flush])

    {client_set, socket_clients} = Map.pop(state.socket_clients, socket_pid)
    {topics, socket_topics} = Map.pop(state.socket_topics, socket_pid, MapSet.new())

    if client_set && MapSet.size(client_set) > 0 do
      client_ids = MapSet.to_list(client_set)
      _ = Yex.Awareness.remove_states(state.awareness, client_ids)

      with {:ok, encoded} <- Yex.Awareness.encode_update(state.awareness, client_ids),
           {:ok, frame} <- Yex.Sync.message_encode({:awareness, encoded}) do
        Enum.each(topics, fn topic ->
          AlexandriaWeb.Endpoint.broadcast(topic, "yjs", {:binary, frame})
        end)
      else
        _ -> :ok
      end
    end

    %{state | monitors: monitors, socket_clients: socket_clients, socket_topics: socket_topics}
  end

  defp extract_author_id(%User{id: id}), do: id
  defp extract_author_id(id) when is_binary(id), do: id
  defp extract_author_id(_), do: nil

  # ---------------------------------------------------------------------------
  # Agent Y.Doc Mutations
  # ---------------------------------------------------------------------------

  defp perform_agent_edit(ydoc, %{"action" => "set_meta", "field" => field, "value" => value})
       when field in ["title", "subtitle", "status"] and is_binary(value) do
    meta = Yex.Doc.get_map(ydoc, "meta")

    Yex.Doc.transaction(ydoc, "agent", fn ->
      Yex.Map.set(meta, field, value)
    end)

    {:ok, %{action: "set_meta", field: field}}
  end

  defp perform_agent_edit(ydoc, %{"action" => "insert_paragraph", "text" => text} = edit)
       when is_binary(text) do
    node_id =
      case edit["node_id"] do
        id when is_binary(id) and id != "" -> id
        _ -> "p-agent-#{Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)}"
      end

    fragment = Yex.Doc.get_xml_fragment(ydoc, "content")

    elem =
      Yex.XmlElementPrelim.new(
        "paragraph",
        [Yex.XmlTextPrelim.from(text)],
        %{"id" => node_id}
      )

    Yex.Doc.transaction(ydoc, "agent", fn ->
      Yex.XmlFragment.push(fragment, elem)
    end)

    {:ok, %{action: "insert_paragraph", node_id: node_id}}
  end

  defp perform_agent_edit(ydoc, %{"action" => "replace_node_text", "node_id" => node_id, "text" => text})
       when is_binary(node_id) and node_id != "" and is_binary(text) do
    fragment = Yex.Doc.get_xml_fragment(ydoc, "content")

    case find_xml_element_by_id(fragment, node_id) do
      nil ->
        {:error, :node_not_found}

      elem ->
        len = Yex.XmlElement.length(elem)

        Yex.Doc.transaction(ydoc, "agent", fn ->
          if len > 0, do: Yex.XmlElement.delete(elem, 0, len)
          Yex.XmlElement.push(elem, Yex.XmlTextPrelim.from(text))
        end)

        {:ok, %{action: "replace_node_text", node_id: node_id}}
    end
  end

  defp perform_agent_edit(_ydoc, _edit), do: {:error, :invalid_edit}

  defp find_xml_element_by_id(parent, target_id) do
    children =
      case parent do
        %Yex.XmlFragment{} -> Yex.XmlFragment.children(parent)
        %Yex.XmlElement{} -> Yex.XmlElement.children(parent)
        _ -> []
      end

    Enum.find_value(children, fn
      %Yex.XmlElement{} = el ->
        if Yex.XmlElement.get_attribute(el, "id") == target_id do
          el
        else
          find_xml_element_by_id(el, target_id)
        end

      _ ->
        nil
    end)
  end
end
