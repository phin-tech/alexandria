defmodule Alexandria.Renderer do
  @moduledoc """
  Behaviour and dispatch module for rendering validated Document ASTs into
  immutable self-contained HTML snapshots.

  Configure the adapter via:

      config :alexandria, :renderer_adapter, Alexandria.Renderer.NodeAdapter
  """

  @callback render(ast :: map(), manifest :: map() | nil, opts :: keyword()) ::
              {:ok, binary()} | {:error, term()}

  def render(ast, manifest \\ nil, opts \\ []) do
    adapter().render(ast, manifest, opts)
  end

  def adapter do
    Application.get_env(:alexandria, :renderer_adapter, Alexandria.Renderer.NodeAdapter)
  end
end
