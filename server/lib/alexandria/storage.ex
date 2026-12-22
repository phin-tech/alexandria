defmodule Alexandria.Storage do
  @moduledoc """
  Behaviour and dispatch module for immutable artifact object storage.

  Configure the adapter via:

      config :alexandria, :storage_adapter, Alexandria.Storage.LocalAdapter
  """

  @callback put(key :: String.t(), data :: binary(), opts :: keyword()) ::
              :ok | {:error, term()}
  @callback get(key :: String.t()) :: {:ok, binary()} | {:error, term()}
  @callback exists?(key :: String.t()) :: boolean()
  @callback delete(key :: String.t()) :: :ok | {:error, term()}

  # Deletes every object stored under the `prefix` directory.
  @callback delete_prefix(prefix :: String.t()) :: :ok | {:error, term()}

  def put(key, data, opts \\ []), do: adapter().put(key, data, opts)
  def get(key), do: adapter().get(key)
  def exists?(key), do: adapter().exists?(key)
  def delete(key), do: adapter().delete(key)
  def delete_prefix(prefix), do: adapter().delete_prefix(prefix)

  def adapter do
    Application.get_env(:alexandria, :storage_adapter, Alexandria.Storage.LocalAdapter)
  end
end
