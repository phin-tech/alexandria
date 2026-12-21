defmodule Alexandria.AppSettings do
  @moduledoc """
  Lightweight Postgres-backed key-value store (`app_settings`) for
  admin-configured instance settings (e.g., default AI provider & BYOK policy).
  """

  use Ecto.Schema
  import Ecto.Changeset

  alias Alexandria.Repo

  @primary_key {:key, :string, autogenerate: false}
  schema "app_settings" do
    field :value, :map, default: %{}

    timestamps(type: :utc_datetime_usec)
  end

  def get(key, default \\ %{}) when is_binary(key) do
    case Repo.get(__MODULE__, key) do
      %__MODULE__{value: val} when is_map(val) -> val
      _ -> default
    end
  rescue
    _ -> default
  end

  def put(key, value) when is_binary(key) and is_map(value) do
    %__MODULE__{}
    |> cast(%{key: key, value: value}, [:key, :value])
    |> validate_required([:key, :value])
    |> Repo.insert(
      on_conflict: {:replace, [:value, :updated_at]},
      conflict_target: :key
    )
  end

  def delete(key) when is_binary(key) do
    case Repo.get(__MODULE__, key) do
      nil -> :ok
      row -> Repo.delete(row)
    end
  end
end
