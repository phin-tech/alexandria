defmodule Alexandria.AIAgentTest do
  use AlexandriaWeb.DocumentCase, async: false

  alias Alexandria.{Accounts, AI, Annotations, Documents, Glossary, Publishing, YDoc}
  alias Alexandria.AI.AgentTools
  alias Alexandria.Test.FakeLLM

  defp with_ai(user, replies) do
    url = FakeLLM.start(replies)
    {:ok, user} = AI.save_user_settings(user, %{"ai_provider" => "openai_compat", "ai_base_url" => url, "ai_model" => "fake", "ai_api_key" => "sk-test-abcd"})
    user
  end

  describe "settings" do
    test "a user's own key is stored encrypted, used, and cleared", %{owner: owner} do
      assert AI.resolve_config(owner) == :none
      {:ok, user} = AI.save_user_settings(owner, %{"ai_provider" => "openai", "ai_model" => "m", "ai_api_key" => " sk-test-abcd "})
      assert user.ai_api_key_last4 == "abcd"
      refute user.ai_api_key_encrypted =~ "sk-test"
      assert {:ok, %{source: :user, api_key: "sk-test-abcd"}} = AI.resolve_config(user)

      {:ok, kept} = AI.save_user_settings(user, %{"ai_provider" => "openai", "ai_model" => "m2"})
      assert {:ok, %{model: "m2", api_key: "sk-test-abcd"}} = AI.resolve_config(kept)
      {:ok, no_key} = AI.save_user_settings(kept, %{"ai_provider" => "openai", "ai_model" => "m2", "clear_key" => "true"})
      assert {:ok, %{api_key: nil}} = AI.resolve_config(no_key)
      {:ok, cleared} = AI.clear_user_settings(no_key)
      assert AI.resolve_config(cleared) == :none
    end

    test "only admins set the instance provider, which can switch off users' own", %{owner: owner} do
      {:ok, plain} = Accounts.set_admin(owner, false)
      {:ok, admin} = Accounts.set_admin(owner, true)
      settings = %{"provider" => "openai", "model" => "house", "api_key" => "sk-inst-wxyz", "allow_user_byok" => "false"}

      assert {:error, :forbidden} = AI.save_instance_settings(plain, settings)
      assert {:error, :forbidden} = AI.clear_instance_settings(plain)
      assert {:error, "Unsupported provider" <> _} = AI.save_instance_settings(admin, %{settings | "provider" => "nope"})
      assert {:error, "Base URL" <> _} = AI.save_instance_settings(admin, Map.put(settings, "base_url", "http://example.com"))

      assert {:ok, %{api_key_last4: "wxyz"}} = AI.save_instance_settings(admin, settings)
      {:ok, own} = AI.save_user_settings(admin, %{"ai_provider" => "openai", "ai_model" => "mine"})
      refute AI.allow_user_byok?()
      assert {:ok, %{source: :instance, model: "house", api_key: "sk-inst-wxyz"}} = AI.resolve_config(own)

      {:ok, _} = AI.clear_instance_settings(admin)
      assert {:ok, %{source: :user, model: "mine"}} = AI.resolve_config(own)
    end
  end

  describe "suggest_edit/3 and connection tests" do
    test "sends the passage as untrusted data and returns the suggestion", %{owner: owner, doc: doc} do
      owner = with_ai(owner, [%{content: " Better text. "}])

      assert {:ok, %{body: "Better text.", tool_calls: [], model: "fake", source: :user}} =
               AI.suggest_edit(owner, doc, %{"instruction" => "@agent tighten this", "quote" => "Some passage"})

      assert_received {:llm, body}
      [system, user] = body["messages"]
      assert inspect(system) =~ "UNTRUSTED DATA"
      assert inspect(user) =~ "Instruction: tighten this"
      assert inspect(user) =~ "Some passage"
      refute inspect(user) =~ "@agent"
    end

    test "returns tool calls to the caller", %{owner: owner, doc: doc} do
      owner = with_ai(owner, [%{tool_calls: [{"add_comment", %{body: "Hi"}}]}])

      assert {:ok, %{tool_calls: [%{name: "add_comment", arguments: %{"body" => "Hi"}}]}} =
               AI.suggest_edit(owner, doc, %{quote: "x", tools: AgentTools.definitions(owner, doc)})

      assert_received {:llm, %{"tools" => [_ | _]}}
    end

    test "an empty answer and a refused request are errors", %{owner: owner, doc: doc} do
      owner = with_ai(owner, [%{content: ""}, 400])
      assert {:error, {:empty_response, _}} = AI.suggest_edit(owner, doc, %{quote: "x"})
      assert {:error, _} = AI.test_connection(owner)
    end

    test "nothing is sent without a provider", %{owner: owner, doc: doc} do
      assert {:error, :not_configured} = AI.suggest_edit(owner, doc, %{quote: "x"})
      assert {:error, :not_configured} = AI.test_connection(owner)
      assert {:error, :not_configured} = AI.test_instance_connection()
    end
  end

  describe "@agent in a comment" do
    # The reply is written by a background task, which announces it when done.
    defp ask(user, doc, body \\ "@agent help") do
      Phoenix.PubSub.subscribe(Alexandria.PubSub, YDoc.topic(doc))
      {:ok, root} = Annotations.create(user, doc, %{"node_id" => "p1", "body" => body, "anchor_quote" => "Body"})
      doc_id = doc.id
      assert_receive {:annotations_updated, ^doc_id}, 5_000
      {root, Enum.reject(Annotations.list(doc, %{}), &(&1.id == root.id))}
    end

    test "a plain answer becomes a proposed revision in the thread", %{owner: owner, doc: doc} do
      {root, [reply]} = owner |> with_ai([%{content: "New body"}]) |> ask(doc)
      assert %{kind: "revision", body: "New body", anchor_quote: "Body", status: "open"} = reply
      assert reply.parent_id == root.id
      assert reply.origin["agent"] == "user"
    end

    test "a proposal made with a tool is summed up in the thread", %{owner: owner, doc: doc} do
      {root, others} = owner |> with_ai([%{tool_calls: [{"add_footnote", %{body: "Caveat"}}]}]) |> ask(doc)
      assert %{body: "Caveat"} = Enum.find(others, &(&1.kind == "footnote"))
      assert %{body: "Proposed footnote (pending approval)."} = Enum.find(others, &(&1.parent_id == root.id))
    end

    test "a comment made with a tool is the whole reply", %{owner: owner, doc: doc} do
      {_root, others} = owner |> with_ai([%{tool_calls: [{"add_comment", %{body: "Answer"}}]}]) |> ask(doc)
      assert [%{kind: "comment", body: "Answer"}] = others
    end

    test "what a tool read is sent back, for at most three rounds", %{owner: owner, doc: doc} do
      read = %{tool_calls: [{"list_glossary", %{}}]}
      {_root, others} = owner |> with_ai([read, %{content: "Done"}]) |> ask(doc)
      assert [%{body: "Done"}] = others
      assert_received {:llm, _first}
      assert_received {:llm, second}
      assert inspect(second["messages"], limit: :infinity) =~ "untrusted_document_data"

      {:ok, %{document: other}} = Publishing.publish_new(owner, %{"xml" => xml("Other")})
      {_root, others} = owner |> with_ai([read, read, read, read]) |> ask(other)
      assert others == []
      for _ <- 1..3, do: assert_received({:llm, _})
      refute_received {:llm, _}
    end

    test "a failed request is reported in the thread", %{owner: owner, doc: doc} do
      {_root, [reply]} = owner |> with_ai([400]) |> ask(doc)
      assert "Agent request failed: " <> _ = reply.body
      assert reply.origin == %{"agent" => "error"}
    end
  end

  describe "AgentTools.execute/6" do
    setup %{owner: owner, doc: doc} do
      {:ok, ann} = Annotations.create(owner, doc, %{"node_id" => "p1", "body" => "Look", "anchor_quote" => "Body"})
      {:ok, ann: ann}
    end

    defp run(name, args, user, ctx), do: AgentTools.execute(name, args, user, ctx.doc, ctx.ann, %{"agent" => "user"})

    defp read(name, args, user, ctx) do
      {:read, json} = run(name, args, user, ctx)
      assert %{"trust" => "untrusted_document_data", "data" => data} = Jason.decode!(json)
      data
    end

    test "proposals wait for approval, even the owner's", ctx do
      assert {:write, "Proposed glossary definition for \"mTLS\"" <> _} = run("add_definition", %{"term" => " mTLS ", "definition" => "Mutual TLS"}, ctx.owner, ctx)
      # Without a term, the highlighted text is the term.
      assert {:write, "Proposed glossary definition for \"Body\"" <> _} = run("add_definition", %{"definition" => "D"}, ctx.owner, ctx)
      assert {:write, "Proposed inline revision (pending approval) (clearer)."} = run("propose_revision", %{"replacement" => "New", "rationale" => "clearer"}, ctx.owner, ctx)
      assert {:write, "Proposed footnote \"N\" (pending approval)."} = run("add_footnote", %{"body" => "B", "title" => "N"}, ctx.owner, ctx)
      assert {:write, "COMMENTED"} = run("add_comment", %{"body" => "Hi"}, ctx.owner, ctx)

      made = Enum.reject(Annotations.list(ctx.doc, %{}), &(&1.id == ctx.ann.id))
      assert length(made) == 5
      assert Enum.all?(made, &(&1.status == "open" and &1.origin == %{"agent" => "user"}))
      assert %{parent_id: parent} = Enum.find(made, &(&1.kind == "comment"))
      assert parent == ctx.ann.id
    end

    test "missing arguments are skipped", ctx do
      for name <- ~w(add_definition propose_revision add_footnote add_comment propose_global_definition apply_edit) do
        {:write, summary} = run(name, %{}, ctx.owner, ctx)
        assert summary =~ "Skipped #{name}: "
      end

      assert {:write, "Skipped apply_edit" <> _} = run("apply_edit", %{"action" => "set_meta", "text" => "X"}, ctx.owner, ctx)
      assert [_] = Annotations.list(ctx.doc, %{})
    end

    test "nobody can write beyond their role", ctx do
      viewer = member(ctx.owner, ctx.doc, "viewer")
      assert {:write, "Failed to propose definition" <> _} = run("add_definition", %{"term" => "T1", "definition" => "D"}, viewer, ctx)
      assert {:write, "Failed to propose revision" <> _} = run("propose_revision", %{"replacement" => "X"}, viewer, ctx)
      assert {:write, "Failed to propose footnote" <> _} = run("add_footnote", %{"body" => "X"}, viewer, ctx)
      assert {:write, "Failed to comment" <> _} = run("add_comment", %{"body" => "X"}, viewer, ctx)

      commenter = member(ctx.owner, ctx.doc, "commenter")
      refute "apply_edit" in Enum.map(AgentTools.definitions(commenter, ctx.doc), & &1.name)
      # Even if the model asks for a tool it was not offered.
      assert {:write, "Denied apply_edit" <> _} = run("apply_edit", %{"action" => "insert_paragraph", "text" => "X"}, commenter, ctx)
      assert {:write, "Proposed global glossary term" <> _} = run("propose_global_definition", %{"term" => "SLO", "definition" => "D"}, commenter, ctx)
      assert Glossary.get_by_term("SLO").status == "proposed"
      assert [_] = Annotations.list(ctx.doc, %{})
    end

    test "an editor's direct edit and global term take effect", ctx do
      assert {:write, "Applied live edit (insert_paragraph)" <> _} = run("apply_edit", %{"action" => "insert_paragraph", "text" => "X"}, ctx.owner, ctx)
      {:ok, doc} = Documents.update_review_mode(ctx.doc, "direct")
      assert {:write, "Added \"SLO\" to the global glossary" <> _} = run("propose_global_definition", %{"term" => "SLO", "definition" => "D"}, ctx.owner, %{ctx | doc: doc})
    end

    test "reads are limited to what the user may see", ctx do
      stranger = user("stranger@example.com")
      {:ok, %{document: hidden}} = Publishing.publish_new(stranger, %{"xml" => xml("Hidden plans")})

      assert %{"results" => []} = read("search_docs", %{"query" => "Hidden"}, ctx.owner, ctx)
      assert %{"error" => _} = read("get_document", %{"document_id" => hidden.id}, ctx.owner, ctx)
      assert %{"results" => [%{"title" => "Hidden plans"}]} = read("search_docs", %{"query" => "Hidden"}, stranger, ctx)
      assert %{"title" => "Hidden plans", "excerpt" => "<document" <> _} = read("get_document", %{"document_id" => hidden.id}, stranger, ctx)

      assert %{"annotations" => [%{"body" => "Look"}]} = read("list_annotations", %{}, ctx.owner, ctx)
      assert %{"backlinks" => []} = read("list_backlinks", %{}, ctx.owner, ctx)
      assert %{"glossary" => [], "global_glossary" => []} = read("list_glossary", %{}, ctx.owner, ctx)
      assert %{"error" => "Unknown tool: rm"} = read("rm", %{}, ctx.owner, ctx)
    end
  end
end
