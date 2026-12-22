defmodule AlexandriaWeb.API.McpFeedbackTest do
  use AlexandriaWeb.ConnCase, async: false

  @moduletag :db

  alias Alexandria.{Accounts, Annotations, Documents, Publishing}

  setup do
    old_renderer = Application.get_env(:alexandria, :renderer_adapter)
    old_dir = Application.get_env(:alexandria, :storage_dir)
    dir = Path.join(System.tmp_dir!(), "alex_feedback_#{System.unique_integer([:positive])}")
    Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)
    Application.put_env(:alexandria, :storage_dir, dir)

    on_exit(fn ->
      File.rm_rf!(dir)
      Application.put_env(:alexandria, :renderer_adapter, old_renderer)
      Application.put_env(:alexandria, :storage_dir, old_dir)
    end)

    {:ok, owner} = Accounts.register_user(%{email: "owner@example.com", password: "password123"})
    {:ok, _, token} = Accounts.create_api_token(owner)
    {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"kind" => "markdown", "markdown" => "# T\n\nText"})

    init = %{"protocolVersion" => "2025-06-18", "capabilities" => %{}, "clientInfo" => %{"name" => "t", "version" => "1"}}
    conn = post_mcp(%{"jsonrpc" => "2.0", "id" => 1, "method" => "initialize", "params" => init}, token, nil)
    [sid] = get_resp_header(conn, "mcp-session-id")
    post_mcp(%{"jsonrpc" => "2.0", "method" => "notifications/initialized"}, token, sid)

    {:ok, owner: owner, doc: doc, call: &call(token, sid, &1, &2)}
  end

  defp wait(ctx, seconds) do
    ctx.call.("alexandria_wait_for_feedback", %{"document_id" => ctx.doc.id, "timeout_seconds" => seconds})["data"]
  end

  defp comment(ctx, body, attrs \\ %{}) do
    {:ok, ann} = Annotations.create(ctx.owner, ctx.doc, Map.merge(%{"node_id" => "p-1", "body" => body}, attrs))
    ann
  end

  test "threads are returned until the agent replies, and again after a human follow-up", ctx do
    assert %{"status" => "timeout", "threads" => []} = wait(ctx, 0)

    root = comment(ctx, "Please shorten")
    assert %{"status" => "feedback", "threads" => [%{"thread_id" => id, "new_messages" => [%{"body" => "Please shorten"}]}]} = wait(ctx, 0)
    assert id == root.id

    reply = %{"document_id" => ctx.doc.id, "node_id" => "p-1", "kind" => "comment", "body" => "Done", "parent_id" => id}
    assert %{"annotation" => %{"parent_id" => ^id, "origin" => %{"agent" => "mcp-agent"}}} = ctx.call.("alexandria_create_annotation", reply)
    assert %{"status" => "timeout"} = wait(ctx, 0)

    comment(ctx, "Shorter still", %{"parent_id" => id})
    assert %{"threads" => [%{"new_messages" => [%{"body" => "Shorter still"}]}]} = wait(ctx, 0)

    {:ok, _} = Annotations.review(ctx.owner, ctx.doc, Annotations.get(ctx.doc, id), %{"status" => "accepted"})
    assert %{"status" => "timeout"} = wait(ctx, 0)
  end

  test "an agent's own top-level comment is not feedback", ctx do
    ctx.call.("alexandria_create_annotation", %{"document_id" => ctx.doc.id, "node_id" => "p-1", "kind" => "comment", "body" => "Note"})
    assert %{"status" => "timeout"} = wait(ctx, 0)
  end

  # Comments on a missing node are listed on the page without opening a block.
  test "agents are shown as Agent, people under their own name", ctx do
    {:ok, _} = ctx.owner |> Ecto.Changeset.change(name: "Olive Owner") |> Alexandria.Repo.update()
    args = %{"document_id" => ctx.doc.id, "node_id" => "gone", "kind" => "comment", "body" => "x"}
    ctx.call.("alexandria_create_annotation", args)
    ctx.call.("alexandria_create_annotation", Map.put(args, "origin", %{"agent" => "Some Bot"}))
    comment(ctx, "from a person")

    labels = ctx.doc |> Annotations.list() |> Enum.map(&Annotations.author_label/1)
    assert labels == ["Agent", "Agent", "Olive Owner"]

    {:ok, _} = Documents.update_visibility(ctx.doc, "shared")

    for path <- ["/documents/#{ctx.doc.id}", "/documents/#{ctx.doc.id}/v/1"] do
      assert build_conn() |> get(path) |> response(200) =~ ~r/Agent\b/, path
    end
  end

  test "a waiting call returns as soon as a comment arrives", ctx do
    waiting = Task.async(fn -> wait(ctx, 10) end)
    refute Task.yield(waiting, 300)

    comment(ctx, "Hello")
    assert %{"status" => "feedback"} = Task.await(waiting, 3_000)
  end

  test "requires permission to comment", ctx do
    {:ok, other} = Accounts.register_user(%{email: "other@example.com", password: "password123"})
    {:ok, _} = Documents.upsert_collaborator(ctx.owner, ctx.doc, %{"email" => other.email, "role" => "viewer"})
    {:ok, _, token} = Accounts.create_api_token(other)
    [sid] = post_mcp(%{"jsonrpc" => "2.0", "id" => 1, "method" => "initialize", "params" => %{"protocolVersion" => "2025-06-18", "capabilities" => %{}, "clientInfo" => %{"name" => "t", "version" => "1"}}}, token, nil) |> get_resp_header("mcp-session-id")
    post_mcp(%{"jsonrpc" => "2.0", "method" => "notifications/initialized"}, token, sid)
    assert %{"error" => _} = call(token, sid, "alexandria_wait_for_feedback", %{"document_id" => ctx.doc.id, "timeout_seconds" => 0})
  end

  defp call(token, sid, name, args) do
    conn =
      post_mcp(%{"jsonrpc" => "2.0", "id" => System.unique_integer([:positive]), "method" => "tools/call", "params" => %{"name" => name, "arguments" => args}}, token, sid)

    [_, json] = Regex.run(~r/^(?:.*?data: )?(\{.*\})/s, conn.resp_body)
    %{"result" => %{"content" => [%{"text" => text}]}} = json |> String.split("\n") |> hd() |> Jason.decode!()
    Jason.decode!(text)
  end

  defp post_mcp(payload, token, sid) do
    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json, text/event-stream")
      |> put_req_header("authorization", "Bearer " <> token)

    conn = if sid, do: put_req_header(conn, "mcp-session-id", sid), else: conn
    dispatch(conn, @endpoint, :post, "/mcp", Jason.encode!(payload))
  end
end
