defmodule Alexandria.Collaboration.Room do
  @moduledoc """
  Supervised per-document collaboration server holding the live `Grove.Tree` CRDT.

  Serializes concurrent human and agent edits, persists snapshots to PostgreSQL,
  broadcasts updates over `Phoenix.PubSub`, and validates converged state before
  publishing an immutable snapshot version.
  """

  use GenServer

  alias Alexandria.Collaboration.{DocumentDraft, TreeCodec}
  alias Alexandria.{Documents, Publishing, Repo}

  def topic(doc_id), do: "alexandria:draft:#{doc_id}"

  def start_link(doc_id) do
    GenServer.start_link(__MODULE__, doc_id, name: via(doc_id))
  end

  def via(doc_id), do: {:via, Registry, {Alexandria.Collaboration.RoomRegistry, doc_id}}

  def get_snapshot(doc_id) do
    GenServer.call(via(doc_id), :get_snapshot)
  end

  def apply_op(doc_id, user, op, meta \\ %{}) do
    GenServer.call(via(doc_id), {:apply_op, user, op, meta})
  end

  def reset_from_latest(doc_id, user) do
    GenServer.call(via(doc_id), {:reset_from_latest, user})
  end

  def publish(doc_id, user, opts \\ %{}) do
    GenServer.call(via(doc_id), {:publish, user, opts}, 30_000)
  end

  # ---------------------------------------------------------------------------
  # GenServer Callbacks
  # ---------------------------------------------------------------------------

  @impl true
  def init(doc_id) do
    doc = Documents.get_document(doc_id)

    case load_or_create_draft(doc) do
      {:ok, draft, tree} ->
        {:ok,
         %{
           doc_id: doc.id,
           draft_id: draft.id,
           base_version: draft.base_version,
           revision: draft.revision,
           tree: tree
         }}

      {:error, reason} ->
        {:stop, reason}
    end
  end

  @impl true
  def handle_call(:get_snapshot, _from, state) do
    {:reply, {:ok, build_snapshot(state)}, state}
  end

  @impl true
  def handle_call({:apply_op, user, op, extra_meta}, _from, state) do
    meta =
      extra_meta
      |> Map.put_new(:user_id, user && user.id)
      |> Map.put_new(:actor, (user && (user.name || user.email)) || "agent")
      |> Map.put_new(:email, user && user.email)

    case TreeCodec.apply_op(state.tree, op, meta) do
      {:ok, new_tree} ->
        new_rev = state.revision + 1
        draft_state = TreeCodec.tree_to_state(new_tree)

        case persist_draft(state.draft_id, state.base_version, new_rev, draft_state, user) do
          {:ok, _draft} ->
            new_state = %{state | tree: new_tree, revision: new_rev}
            snapshot = build_snapshot(new_state)
            broadcast(state.doc_id, {:draft_updated, state.doc_id, snapshot})
            {:reply, {:ok, snapshot}, new_state}

          {:error, reason} ->
            {:reply, {:error, reason}, state}
        end

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:reset_from_latest, user}, _from, state) do
    doc = Documents.get_document(state.doc_id)
    version = Documents.get_version(doc, "latest")
    tree = init_tree_from_version(doc, version)
    new_rev = state.revision + 1
    draft_state = TreeCodec.tree_to_state(tree)

    case persist_draft(state.draft_id, version.version, new_rev, draft_state, user) do
      {:ok, _} ->
        new_state = %{state | tree: tree, base_version: version.version, revision: new_rev}
        snapshot = build_snapshot(new_state)
        broadcast(state.doc_id, {:draft_updated, state.doc_id, snapshot})
        {:reply, {:ok, snapshot}, new_state}

      {:error, reason} ->
        {:reply, {:error, reason}, state}
    end
  end

  @impl true
  def handle_call({:publish, user, opts}, _from, state) do
    doc = Documents.get_document(state.doc_id)

    case TreeCodec.validate_tree(state.tree) do
      {:error, %{errors: errors}} ->
        {:reply, {:error, {:validation_failed, errors}}, state}

      {:ok, %{xml: xml}} ->
        attrs = %{
          "xml" => xml,
          "provenance" =>
            Map.merge(
              %{"harness" => "alexandria-grove-v3", "notes" => "Published from collaborative draft rev #{state.revision}"},
              Map.get(opts, "provenance") || Map.get(opts, :provenance) || %{}
            ),
          "context" => Map.get(opts, "context") || Map.get(opts, :context) || [],
          "assets" => []
        }

        case Publishing.publish_version(user, doc, attrs) do
          {:ok, %{version: new_ver} = pub_result} ->
            draft_state = TreeCodec.tree_to_state(state.tree)
            new_rev = state.revision + 1

            _ = persist_draft(state.draft_id, new_ver.version, new_rev, draft_state, user)

            new_state = %{state | base_version: new_ver.version, revision: new_rev}
            broadcast(state.doc_id, {:draft_published, state.doc_id, new_ver.version})
            {:reply, {:ok, pub_result}, new_state}

          {:error, reason} ->
            {:reply, {:error, reason}, state}
        end
    end
  end

  # ---------------------------------------------------------------------------
  # Persistence & Snapshot Helpers
  # ---------------------------------------------------------------------------

  defp load_or_create_draft(nil), do: {:error, :document_not_found}

  defp load_or_create_draft(doc) do
    case Repo.get_by(DocumentDraft, document_id: doc.id) do
      %DocumentDraft{} = draft ->
        tree = TreeCodec.state_to_tree(draft.state, "doc-#{doc.id}")
        {:ok, draft, tree}

      nil ->
        version = Documents.get_version(doc, "latest")
        tree = init_tree_from_version(doc, version)
        plain = TreeCodec.tree_to_state(tree)

        cs =
          DocumentDraft.changeset(%DocumentDraft{}, %{
            document_id: doc.id,
            base_version: if(version, do: version.version, else: 1),
            revision: 0,
            state: plain,
            updated_by_id: doc.owner_id
          })

        case Repo.insert(cs) do
          {:ok, draft} -> {:ok, draft, tree}
          {:error, _} -> {:error, :draft_init_failed}
        end
    end
  end

  defp init_tree_from_version(_doc, nil), do: TreeCodec.ast_to_tree(%{"sections" => []}, "server")

  defp init_tree_from_version(doc, version) do
    with {:ok, raw} <- Documents.read_artifact(version.ast_key),
         {:ok, ast} <- Jason.decode(raw) do
      TreeCodec.ast_to_tree(ast, "doc-#{doc.id}")
    else
      _ ->
        TreeCodec.ast_to_tree(
          %{"id" => doc.slug || doc.id, "title" => version.title, "sections" => []},
          "doc-#{doc.id}"
        )
    end
  end

  defp persist_draft(draft_id, base_version, revision, plain_state, user) do
    case Repo.get(DocumentDraft, draft_id) do
      nil ->
        {:error, :draft_not_found}

      draft ->
        draft
        |> DocumentDraft.changeset(%{
          base_version: base_version,
          revision: revision,
          state: plain_state,
          updated_by_id: user && user.id
        })
        |> Repo.update()
    end
  end

  defp build_snapshot(state) do
    {valid?, validation_errors} =
      case TreeCodec.validate_tree(state.tree) do
        {:ok, _} -> {true, []}
        {:error, %{errors: errs}} -> {false, errs}
      end

    %{
      document_id: state.doc_id,
      base_version: state.base_version,
      revision: state.revision,
      root: TreeCodec.root_attrs(state.tree),
      outline: TreeCodec.outline(state.tree),
      can_undo: Grove.Tree.can_undo?(state.tree),
      can_redo: Grove.Tree.can_redo?(state.tree),
      valid: valid?,
      validation_errors: validation_errors,
      history: TreeCodec.recent_history(state.tree, 12)
    }
  end

  defp broadcast(doc_id, msg) do
    Phoenix.PubSub.broadcast(Alexandria.PubSub, topic(doc_id), msg)
  end
end
