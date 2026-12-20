exclude = ExUnit.configuration()[:exclude] || []

ExUnit.start()

unless :db in exclude do
  Ecto.Adapters.SQL.Sandbox.mode(Alexandria.Repo, :manual)
end
