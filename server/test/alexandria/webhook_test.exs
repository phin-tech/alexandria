defmodule Alexandria.WebhookTest do
  use AlexandriaWeb.DocumentCase, async: false

  import ExUnit.CaptureLog

  alias Alexandria.{Annotations, Documents}

  defmodule Receiver do
    def init(opts), do: opts

    def call(conn, {test, status}) do
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:webhook, Jason.decode!(body)})
      Plug.Conn.send_resp(conn, status, "")
    end
  end

  # Comments on a document whose webhook answers with `status`; returns the log.
  defp deliver(owner, doc, status) do
    {:ok, server} = Bandit.start_link(plug: {Receiver, {self(), status}}, port: 0, ip: {127, 0, 0, 1}, startup_log: false)
    {:ok, {_, port}} = ThousandIsland.listener_info(server)
    {:ok, doc} = Documents.update_metadata(doc, %{webhook_url: "http://localhost:#{port}/hook/s3cret"})

    capture_log(fn ->
      {:ok, _} = Annotations.create(owner, doc, %{"node_id" => "p1", "body" => "Hi"})
      assert_receive {:webhook, %{}}, 5_000
      # Closing the server waits for the response; then the sender logs it.
      Supervisor.stop(server)
      Process.sleep(100) # eww-ignore: the sending task is not linked to anything we can wait for
    end)
  end

  test "a refused delivery is logged, without the URL's secret path", %{owner: owner, doc: doc} do
    log = deliver(owner, doc, 500)
    assert log =~ "Webhook to localhost failed: HTTP 500"
    refute log =~ "s3cret"
  end

  test "a successful delivery is not logged", %{owner: owner, doc: doc} do
    refute deliver(owner, doc, 204) =~ "Webhook"
  end
end
