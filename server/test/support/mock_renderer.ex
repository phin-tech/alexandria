defmodule Alexandria.Test.MockRenderer do
  @behaviour Alexandria.Renderer

  @impl true
  def render(ast, manifest, opts) do
    title = ast["title"] || "Untitled"
    version = manifest && manifest["version"]
    asset_base = Keyword.get(opts, :asset_base_url, "")
    reader_header = Keyword.get(opts, :reader_header)

    header_html =
      if is_map(reader_header) do
        back = reader_header["back_url"] || ""
        ann_url = reader_header["annotations_url"] || ""
        count = reader_header["annotations_count"] || 0
        prov = reader_header["provenance_label"] || ""
        "<header data-reader-header=\"true\" data-back=\"#{back}\" data-annotations=\"#{ann_url}\" data-count=\"#{count}\" data-provenance=\"#{prov}\">Reader Bar</header>"
      else
        ""
      end

    html = """
    <!DOCTYPE html>
    <html lang="en">
      <head><meta charset="utf-8"><title>#{title}</title></head>
      <body data-version="#{version}" data-asset-base="#{asset_base}">
        #{header_html}
        <article><h1>#{title}</h1></article>
      </body>
    </html>
    """

    {:ok, html}
  end
end
