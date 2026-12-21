defmodule Alexandria.Release do
  @moduledoc """
  Release tasks executed without Mix during container startup or maintenance.
  """

  @app :alexandria

  def migrate do
    load_app()

    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def bootstrap_admin do
    email = System.get_env("BOOTSTRAP_ADMIN_EMAIL")
    password = System.get_env("BOOTSTRAP_ADMIN_PASSWORD")

    if is_binary(email) and String.trim(email) != "" do
      load_app()

      {:ok, _, _} =
        Ecto.Migrator.with_repo(Alexandria.Repo, fn _repo ->
          case Alexandria.Accounts.ensure_bootstrap_admin(email, password) do
            {:ok, user} ->
              IO.puts("Bootstrap admin ready: #{user.email}")

            {:error, reason} ->
              IO.puts(:stderr, "Bootstrap admin skipped: #{inspect(reason)}")

            :noop ->
              :ok
          end
        end)
    end
  end

  defp repos do
    Application.fetch_env!(@app, :ecto_repos)
  end

  defp load_app do
    Application.load(@app)
  end
end
