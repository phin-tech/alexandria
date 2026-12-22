defmodule Alexandria.Storage.LocalAdapter do
  @moduledoc """
  Local filesystem object storage adapter with strict path traversal checks
  and atomic temp-file-then-rename writes.
  """

  @behaviour Alexandria.Storage

  @impl true
  def put(key, data, _opts \\ []) when is_binary(key) and is_binary(data) do
    with {:ok, path} <- resolve_path(key) do
      dir = Path.dirname(path)
      tmp_path = path <> ".tmp." <> Base.url_encode64(:crypto.strong_rand_bytes(8), padding: false)

      with :ok <- File.mkdir_p(dir),
           :ok <- File.write(tmp_path, data),
           :ok <- File.rename(tmp_path, path) do
        :ok
      else
        {:error, reason} ->
          _ = File.rm(tmp_path)
          {:error, reason}
      end
    end
  end

  @impl true
  def get(key) when is_binary(key) do
    with {:ok, path} <- resolve_path(key) do
      case File.read(path) do
        {:ok, binary} -> {:ok, binary}
        {:error, :enoent} -> {:error, :not_found}
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @impl true
  def exists?(key) when is_binary(key) do
    case resolve_path(key) do
      {:ok, path} -> File.regular?(path)
      {:error, _} -> false
    end
  end

  @impl true
  def delete(key) when is_binary(key) do
    with {:ok, path} <- resolve_path(key) do
      case File.rm(path) do
        :ok -> :ok
        {:error, :enoent} -> :ok
        {:error, reason} -> {:error, reason}
      end
    end
  end

  @impl true
  def delete_prefix(prefix) when is_binary(prefix) do
    with {:ok, path} <- resolve_path(prefix) do
      case File.rm_rf(path) do
        {:ok, _} -> :ok
        {:error, reason, _file} -> {:error, reason}
      end
    end
  end

  @doc """
  Validates a storage key and resolves it inside the configured storage root.
  Rejects absolute paths, null bytes, backslashes, and `..` path traversal.
  """
  def resolve_path(key, base_dir \\ storage_dir())

  def resolve_path(key, base_dir) when is_binary(key) and is_binary(base_dir) do
    cond do
      key == "" ->
        {:error, :invalid_key}

      String.contains?(key, <<0>>) ->
        {:error, :invalid_key}

      String.starts_with?(key, "/") or String.starts_with?(key, "\\") ->
        {:error, :invalid_key}

      String.contains?(key, "\\") ->
        {:error, :invalid_key}

      Enum.any?(String.split(key, "/"), fn seg -> seg in ["..", "", "."] end) ->
        {:error, :invalid_key}

      true ->
        expanded_base = Path.expand(base_dir)
        expanded_path = Path.expand(key, expanded_base)

        if String.starts_with?(expanded_path, expanded_base <> "/") do
          {:ok, expanded_path}
        else
          {:error, :invalid_key}
        end
    end
  end

  defp storage_dir do
    Application.get_env(:alexandria, :storage_dir, Path.expand("priv/uploads", File.cwd!()))
  end
end
