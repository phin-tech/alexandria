defmodule Alexandria.Test.FakeLLM do
  @moduledoc """
  A local OpenAI-compatible chat server. Answers requests with the scripted
  replies in order and sends each decoded request to the test as `{:llm, body}`.

  A reply is a message map (`%{content: "..."}` or `%{tool_calls: [{name, args}]}`)
  or an HTTP status to fail with.
  """

  import Plug.Conn

  def start(replies) do
    {:ok, script} = Agent.start_link(fn -> replies end)
    {:ok, server} = Bandit.start_link(plug: {__MODULE__, {self(), script}}, port: 0, ip: {127, 0, 0, 1}, startup_log: false)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    "http://127.0.0.1:#{port}/v1"
  end

  def init(opts), do: opts

  def call(conn, {test, script}) do
    {:ok, body, conn} = read_body(conn)
    send(test, {:llm, Jason.decode!(body)})

    case Agent.get_and_update(script, fn [reply | rest] -> {reply, rest} end) do
      status when is_integer(status) -> respond(conn, status, %{error: %{message: "refused"}})
      message -> respond(conn, 200, completion(message))
    end
  end

  defp respond(conn, status, body) do
    conn |> put_resp_content_type("application/json") |> send_resp(status, Jason.encode!(body))
  end

  defp completion(message) do
    calls =
      for {{name, args}, i} <- Enum.with_index(message[:tool_calls] || []) do
        %{id: "call_#{i}", type: "function", function: %{name: name, arguments: Jason.encode!(args)}}
      end

    %{
      id: "x",
      object: "chat.completion",
      model: "fake",
      choices: [
        %{
          index: 0,
          finish_reason: if(calls == [], do: "stop", else: "tool_calls"),
          message: Map.merge(%{role: "assistant", content: message[:content]}, if(calls == [], do: %{}, else: %{tool_calls: calls}))
        }
      ],
      usage: %{prompt_tokens: 1, completion_tokens: 1, total_tokens: 2}
    }
  end
end
