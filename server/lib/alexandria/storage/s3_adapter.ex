defmodule Alexandria.Storage.S3Adapter do
  @moduledoc """
  Placeholder S3-compatible object storage adapter (AWS S3, MinIO, Cloudflare R2).

  This stub implements `Alexandria.Storage` so production deployments can swap
  storage backends without changing publishing or retrieval code.

  Planned configuration:

      config :alexandria,
        storage_adapter: Alexandria.Storage.S3Adapter,
        s3: [
          bucket: System.fetch_env!("ALEXANDRIA_S3_BUCKET"),
          region: System.get_env("ALEXANDRIA_S3_REGION", "us-east-1"),
          endpoint: System.get_env("ALEXANDRIA_S3_ENDPOINT"),
          prefix: System.get_env("ALEXANDRIA_S3_PREFIX", "")
        ]
  """

  @behaviour Alexandria.Storage

  @impl true
  def put(_key, _data, _opts \\ []), do: {:error, :not_configured}

  @impl true
  def get(_key), do: {:error, :not_configured}

  @impl true
  def exists?(_key), do: false

  @impl true
  def delete(_key), do: {:error, :not_configured}

  @impl true
  def delete_prefix(_prefix), do: {:error, :not_configured}
end
