defmodule AlexandriaWeb.DocumentCase do
  @moduledoc """
  Database-backed tests around one published document, with a mock renderer and
  a storage directory of its own. Provides `owner`, `doc` and helpers for other
  users, roles, sessions and API tokens.
  """

  use ExUnit.CaseTemplate

  alias Alexandria.{Accounts, Documents, Publishing}

  using do
    quote do
      @endpoint AlexandriaWeb.Endpoint

      import Plug.Conn
      import Phoenix.ConnTest
      import AlexandriaWeb.DocumentCase

      @moduletag :db
    end
  end

  setup tags do
    Alexandria.DataCase.setup_sandbox(tags)

    old = for k <- [:renderer_adapter, :storage_dir], do: {k, Application.get_env(:alexandria, k)}
    dir = Path.join(System.tmp_dir!(), "alex_doc_case_#{System.unique_integer([:positive])}")
    Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)
    Application.put_env(:alexandria, :storage_dir, dir)

    owner = user("owner@example.com")
    {:ok, %{document: doc}} = Publishing.publish_new(owner, %{"xml" => xml("One")})

    on_exit(fn ->
      with [{pid, _}] <- Registry.lookup(Alexandria.YDocRegistry, doc.id) do
        DynamicSupervisor.terminate_child(Alexandria.YDocSupervisor, pid)
      end

      File.rm_rf!(dir)

      Enum.each(old, fn
        {k, nil} -> Application.delete_env(:alexandria, k)
        {k, v} -> Application.put_env(:alexandria, k, v)
      end)
    end)

    {:ok, conn: Phoenix.ConnTest.build_conn(), owner: owner, doc: doc}
  end

  def xml(title, body \\ "Body") do
    ~s(<document version="1.0"><title>#{title}</title><section id="s1"><heading>H</heading><paragraph id="p1">#{body}</paragraph></section></document>)
  end

  def user(email) do
    {:ok, user} = Accounts.register_user(%{email: email, password: "password123"})
    user
  end

  @doc "Registers a user and gives them a role on the document."
  def member(owner, doc, role) do
    member = user("#{role}@example.com")
    {:ok, _} = Documents.upsert_collaborator(owner, doc, %{"email" => member.email, "role" => role})
    member
  end

  def publish_v2(owner, doc) do
    {:ok, %{document: doc}} = Publishing.publish_version(owner, doc, %{"xml" => xml("Two", "Changed")})
    doc
  end

  def sign_in(user) do
    Phoenix.ConnTest.build_conn()
    |> Phoenix.ConnTest.dispatch(AlexandriaWeb.Endpoint, :post, "/session", %{
      "session" => %{"email" => user.email, "password" => "password123"}
    })
    |> Phoenix.ConnTest.recycle()
  end

  def bearer(user) do
    {:ok, _, token} = Accounts.create_api_token(user)
    Plug.Conn.put_req_header(Phoenix.ConnTest.build_conn(), "authorization", "Bearer " <> token)
  end
end
