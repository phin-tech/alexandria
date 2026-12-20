defmodule Alexandria.Test.MockRenderer do
  @behaviour Alexandria.Renderer

  @impl true
  def render(ast, manifest, opts) do
    title = ast["title"] || "Untitled"
    version = manifest && manifest["version"]
    asset_base = Keyword.get(opts, :asset_base_url, "")

    html = """
    <!DOCTYPE html>
    <html lang="en">
      <head><meta charset="utf-8"><title>#{title}</title></head>
      <body data-version="#{version}" data-asset-base="#{asset_base}">
        <article><h1>#{title}</h1></article>
      </body>
    </html>
    """

    {:ok, html}
  end
end
