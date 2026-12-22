defmodule AlexandriaWeb.Layouts do
  use AlexandriaWeb, :html

  embed_templates "layouts/*"

  @doc """
  URL of a file in `priv/static` that changes whenever the file does, so
  browsers and CDNs never pair a cached script with pages from a newer release.
  """
  def asset_url("/" <> path) do
    case File.stat(Application.app_dir(:alexandria, ["priv/static/", path])) do
      {:ok, %{size: size, mtime: mtime}} -> "/#{path}?v=#{:erlang.phash2({size, mtime})}"
      {:error, _} -> "/#{path}"
    end
  end
end
