defmodule Alexandria.XML.SvgSanitizerTest do
  use ExUnit.Case, async: true

  alias Alexandria.XML.SvgSanitizer

  test "strips script, foreignObject, event handlers, and external URLs from SVG" do
    dirty = """
    <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 100 100" onload="alert(1)">
      <script>alert('xss')</script>
      <foreignObject width="50" height="50"><div xmlns="http://www.w3.org/1999/xhtml">bad</div></foreignObject>
      <rect x="10" y="10" width="80" height="80" fill="#1d4ed8" onclick="evil()"/>
      <text x="20" y="50" fill="#fff">Safe</text>
    </svg>
    """

    assert {:ok, clean} = SvgSanitizer.sanitize_svg(dirty)
    refute clean =~ "<script"
    refute clean =~ "foreignObject"
    refute clean =~ "onload"
    refute clean =~ "onclick"
    assert clean =~ "<rect"
    assert clean =~ "Safe"
  end

  test "rejects DOCTYPE and ENTITY declarations" do
    xxe = ~s(<!DOCTYPE svg [<!ENTITY xxe "boom">]><svg xmlns="http://www.w3.org/2000/svg"><text>&xxe;</text></svg>)
    assert {:error, :forbidden_entity} = SvgSanitizer.sanitize_svg(xxe)
  end

  test "converts .excalidraw JSON primitives into safe static SVG" do
    payload =
      Jason.encode!(%{
        "type" => "excalidraw",
        "elements" => [
          %{
            "type" => "rectangle",
            "x" => 10,
            "y" => 10,
            "width" => 120,
            "height" => 60,
            "strokeColor" => "#1d4ed8",
            "backgroundColor" => "#eff4ff",
            "roundness" => %{"type" => 3}
          },
          %{
            "type" => "text",
            "x" => 24,
            "y" => 30,
            "fontSize" => 16,
            "text" => "Service <A>",
            "strokeColor" => "#1c1917"
          },
          %{
            "type" => "arrow",
            "x" => 130,
            "y" => 40,
            "width" => 80,
            "height" => 0,
            "points" => [[0, 0], [80, 0]],
            "strokeColor" => "#1c1917"
          },
          %{"type" => "rectangle", "isDeleted" => true, "x" => 0, "y" => 0, "width" => 10, "height" => 10}
        ]
      })

    assert {:ok, svg} = SvgSanitizer.excalidraw_to_svg(payload)
    assert svg =~ "<svg "
    assert svg =~ "<rect "
    assert svg =~ "marker-end=\"url(#ex-arrow)\""
    assert svg =~ "Service &lt;A&gt;"
    refute svg =~ "<script"
  end

  test "rejects invalid excalidraw payloads" do
    assert {:error, :invalid_json} = SvgSanitizer.excalidraw_to_svg("{nope")
    assert {:error, :empty_excalidraw} = SvgSanitizer.excalidraw_to_svg(~s({"elements":[]}))
  end
end
