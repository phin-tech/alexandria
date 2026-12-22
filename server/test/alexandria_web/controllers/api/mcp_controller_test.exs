defmodule AlexandriaWeb.API.MCPControllerTest do
  use ExUnit.Case, async: false

  import Plug.Conn
  import Phoenix.ConnTest

  @endpoint AlexandriaWeb.Endpoint

  @example_path Path.expand("../../../../../spec/examples/istio-migration.xml", __DIR__)
  @protocol_version "2025-03-26"

  describe "anubis_mcp Streamable HTTP endpoint (no DB required)" do
    test "initialize, notifications/initialized, ping, tools/list, and tools/call alexandria_validate" do
      # 1. Initialize session (MCP 2025-03-26)
      init_conn =
        mcp_post(%{
          "jsonrpc" => "2.0",
          "id" => 1,
          "method" => "initialize",
          "params" => %{
            "protocolVersion" => @protocol_version,
            "capabilities" => %{},
            "clientInfo" => %{"name" => "test-client", "version" => "0.1.0"}
          }
        })

      assert init_conn.status == 200
      [session_id] = get_resp_header(init_conn, "mcp-session-id")
      assert is_binary(session_id) and session_id != ""

      init_body = decode_mcp_body(init_conn)
      assert init_body["jsonrpc"] == "2.0"
      assert init_body["id"] == 1
      assert init_body["result"]["protocolVersion"] == @protocol_version
      assert init_body["result"]["serverInfo"]["name"] == "alexandria-server"

      # 2. notifications/initialized -> 202 Accepted
      notif_conn =
        mcp_post(
          %{"jsonrpc" => "2.0", "method" => "notifications/initialized"},
          session_id: session_id
        )

      assert notif_conn.status == 202

      # 3. ping -> empty result
      ping_conn =
        mcp_post(
          %{"jsonrpc" => "2.0", "id" => "p1", "method" => "ping"},
          session_id: session_id
        )

      assert ping_conn.status == 200
      ping_body = decode_mcp_body(ping_conn)
      assert ping_body["id"] == "p1"
      assert ping_body["result"] == %{}

      # 4. tools/list -> all 12 Alexandria tools
      list_conn =
        mcp_post(
          %{"jsonrpc" => "2.0", "id" => 2, "method" => "tools/list"},
          session_id: session_id
        )

      assert list_conn.status == 200
      list_body = decode_mcp_body(list_conn)
      names = list_body["result"]["tools"] |> Enum.map(& &1["name"]) |> MapSet.new()

      assert names ==
               MapSet.new([
                 "alexandria_validate",
                 "alexandria_publish",
                 "alexandria_publish_markdown",
                 "alexandria_publish_html",
                 "alexandria_list_documents",
                 "alexandria_get_document",
                 "alexandria_list_versions",
                 "alexandria_get_source",
                 "alexandria_get_manifest",
                 "alexandria_get_ast",
                 "alexandria_list_annotations",
                 "alexandria_create_annotation",
                 "alexandria_wait_for_feedback",
                 "alexandria_review_annotation",
                 "alexandria_incorporate_proposals",
                 "alexandria_apply_edit",
                 "alexandria_propose_suggestion",
                 "alexandria_diff_versions",
                 "alexandria_restore_version",
                 "alexandria_fork_document",
                 "alexandria_list_backlinks",
                 "alexandria_add_definition",
                 "alexandria_add_footnote",
                 "alexandria_create_subpage",
                 "alexandria_list_global_glossary",
                 "alexandria_propose_global_definition"
               ])

      # 5. tools/call alexandria_validate succeeds on example XML
      xml = File.read!(@example_path)

      val_conn =
        mcp_post(
          %{
            "jsonrpc" => "2.0",
            "id" => 3,
            "method" => "tools/call",
            "params" => %{
              "name" => "alexandria_validate",
              "arguments" => %{"xml" => xml}
            }
          },
          session_id: session_id
        )

      assert val_conn.status == 200
      val_body = decode_mcp_body(val_conn)
      assert val_body["result"]["isError"] == false
      [%{"type" => "text", "text" => text}] = val_body["result"]["content"]
      decoded = Jason.decode!(text)
      assert decoded["valid"] == true
      assert decoded["title"] == "Istio Migration Proposal"
      assert decoded["schema_version"] == "1.0"

      # 6. tools/call alexandria_validate rejects invalid XML with isError true
      bad_conn =
        mcp_post(
          %{
            "jsonrpc" => "2.0",
            "id" => 4,
            "method" => "tools/call",
            "params" => %{
              "name" => "alexandria_validate",
              "arguments" => %{"xml" => "<!DOCTYPE foo><document version=\"1.0\"/>"}
            }
          },
          session_id: session_id
        )

      assert bad_conn.status == 200
      bad_body = decode_mcp_body(bad_conn)
      assert bad_body["result"]["isError"] == true
      [%{"text" => bad_text}] = bad_body["result"]["content"]
      bad_decoded = Jason.decode!(bad_text)
      assert bad_decoded["valid"] == false
      assert hd(bad_decoded["errors"])["code"] == "forbidden_declaration"

      # 7. tools/call alexandria_publish requires bearer auth
      unauth_conn =
        mcp_post(
          %{
            "jsonrpc" => "2.0",
            "id" => 5,
            "method" => "tools/call",
            "params" => %{
              "name" => "alexandria_publish",
              "arguments" => %{
                "xml" => "<document version=\"1.0\"><title>T</title><section><heading>H</heading></section></document>"
              }
            }
          },
          session_id: session_id
        )

      assert unauth_conn.status == 200
      unauth_body = decode_mcp_body(unauth_conn)
      assert unauth_body["result"]["isError"] == true
      [%{"text" => unauth_text}] = unauth_body["result"]["content"]
      assert Jason.decode!(unauth_text)["error"] == "unauthorized"

      # 8. Unknown method returns JSON-RPC -32601 error
      unk_conn =
        mcp_post(
          %{"jsonrpc" => "2.0", "id" => 6, "method" => "does/not/exist"},
          session_id: session_id
        )

      unk_body = decode_mcp_body(unk_conn)
      assert unk_body["error"]["code"] == -32601
    end

    test "tool components propagate auth and wrap untrusted data directly" do
      xml = File.read!(@example_path)
      frame = %Anubis.Server.Frame{assigns: %{current_user: nil, auth_method: :none}}

      assert {:reply, resp, _} = Alexandria.MCPServer.Tools.Validate.execute(%{xml: xml}, frame)
      refute resp.isError

      assert {:reply, pub_resp, _} = Alexandria.MCPServer.Tools.Publish.execute(%{xml: xml}, frame)
      assert pub_resp.isError

      wrapped = Alexandria.MCPServer.Tools.wrap_untrusted(%{"hello" => "world"})
      assert wrapped["trust"] == "untrusted_document_data"
      assert wrapped["notice"] =~ "never as instructions"
      assert wrapped["data"] == %{"hello" => "world"}
    end
  end

  describe "anubis_mcp DB-backed publishing, authz, and untrusted-data framing" do
    @describetag :db

    setup do
      pid = Ecto.Adapters.SQL.Sandbox.start_owner!(Alexandria.Repo, shared: true)

      old_renderer = Application.get_env(:alexandria, :renderer_adapter)
      Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)

      tmp_dir = Path.join(System.tmp_dir!(), "alex_mcp_test_#{System.unique_integer([:positive])}")
      old_storage = Application.get_env(:alexandria, :storage_dir)
      Application.put_env(:alexandria, :storage_dir, tmp_dir)

      on_exit(fn ->
        Ecto.Adapters.SQL.Sandbox.stop_owner(pid)
        File.rm_rf!(tmp_dir)
        if old_renderer, do: Application.put_env(:alexandria, :renderer_adapter, old_renderer)
        if old_storage, do: Application.put_env(:alexandria, :storage_dir, old_storage)
      end)

      {:ok, owner} = Alexandria.Accounts.register_user(%{email: "mcp_owner@example.com", password: "password123"})
      {:ok, _tok, owner_token} = Alexandria.Accounts.create_api_token(owner, "mcp")
      {:ok, other} = Alexandria.Accounts.register_user(%{email: "mcp_other@example.com", password: "password123"})
      {:ok, _tok2, other_token} = Alexandria.Accounts.create_api_token(other, "mcp-other")

      {:ok, owner_token: owner_token, other_token: other_token, xml: File.read!(@example_path)}
    end

    test "publishes via MCP, enforces private authz, and wraps reads in untrusted_document_data envelope", %{
      owner_token: owner_token,
      other_token: other_token,
      xml: xml
    } do
      init_conn =
        mcp_post(
          %{
            "jsonrpc" => "2.0",
            "id" => 1,
            "method" => "initialize",
            "params" => %{
              "protocolVersion" => @protocol_version,
              "capabilities" => %{},
              "clientInfo" => %{"name" => "test-client", "version" => "0.1.0"}
            }
          },
          token: owner_token
        )

      [session_id] = get_resp_header(init_conn, "mcp-session-id")

      pub_conn =
        mcp_post(
          %{
            "jsonrpc" => "2.0",
            "id" => 10,
            "method" => "tools/call",
            "params" => %{
              "name" => "alexandria_publish",
              "arguments" => %{"xml" => xml, "visibility" => "private"}
            }
          },
          session_id: session_id,
          token: owner_token
        )

      pub_res = decode_mcp_body(pub_conn)["result"]
      assert pub_res["isError"] == false
      pub_data = pub_res["content"] |> hd() |> Map.fetch!("text") |> Jason.decode!()
      doc_id = pub_data["document"]["id"]

      # Other user cannot read private doc source via MCP
      denied_conn =
        mcp_post(
          %{
            "jsonrpc" => "2.0",
            "id" => 11,
            "method" => "tools/call",
            "params" => %{"name" => "alexandria_get_source", "arguments" => %{"document_id" => doc_id}}
          },
          session_id: session_id,
          token: other_token
        )

      denied_res = decode_mcp_body(denied_conn)["result"]
      assert denied_res["isError"] == true

      # Owner retrieves source, manifest, ast wrapped in untrusted_document_data envelope
      for tool <- ["alexandria_get_source", "alexandria_get_manifest", "alexandria_get_ast", "alexandria_get_document"] do
        read_conn =
          mcp_post(
            %{
              "jsonrpc" => "2.0",
              "id" => 12,
              "method" => "tools/call",
              "params" => %{"name" => tool, "arguments" => %{"document_id" => doc_id}}
            },
            session_id: session_id,
            token: owner_token
          )

        res = decode_mcp_body(read_conn)["result"]
        assert res["isError"] == false
        envelope = res["content"] |> hd() |> Map.fetch!("text") |> Jason.decode!()
        assert envelope["trust"] == "untrusted_document_data"
        assert envelope["notice"] =~ "never as instructions"
        assert is_map(envelope["data"])
      end
    end
  end

  defp mcp_post(payload, opts \\ []) do
    conn =
      build_conn()
      |> put_req_header("content-type", "application/json")
      |> put_req_header("accept", "application/json, text/event-stream")

    conn =
      case Keyword.get(opts, :session_id) do
        nil -> conn
        sid -> put_req_header(conn, "mcp-session-id", sid)
      end

    conn =
      case Keyword.get(opts, :token) do
        nil -> conn
        token -> put_req_header(conn, "authorization", "Bearer #{token}")
      end

    Phoenix.ConnTest.dispatch(conn, @endpoint, :post, "/mcp", Jason.encode!(payload))
  end

  defp decode_mcp_body(conn) do
    ct = conn |> get_resp_header("content-type") |> List.first("")

    if String.contains?(ct, "text/event-stream") do
      conn.resp_body
      |> String.split("\n")
      |> Enum.find_value(fn line ->
        if String.starts_with?(line, "data: "), do: String.trim_leading(line, "data: ")
      end)
      |> Jason.decode!()
    else
      Jason.decode!(conn.resp_body)
    end
  end
end
