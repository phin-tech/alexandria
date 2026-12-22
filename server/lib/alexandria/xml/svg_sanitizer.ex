defmodule Alexandria.XML.SvgSanitizer do
  @moduledoc """
  Entity-safe SVG sanitizer and lightweight `.excalidraw` JSON -> static SVG
  converter for uploaded vector diagrams.

  Outputs are always served with `Content-Security-Policy: default-src 'none'`
  and rendered inside `<img>` tags (never raw inline HTML).
  """

  require Record

  alias Alexandria.XML.NameGuard

  Record.defrecordp(:xmlElement, Record.extract(:xmlElement, from_lib: "xmerl/include/xmerl.hrl"))
  Record.defrecordp(:xmlAttribute, Record.extract(:xmlAttribute, from_lib: "xmerl/include/xmerl.hrl"))
  Record.defrecordp(:xmlText, Record.extract(:xmlText, from_lib: "xmerl/include/xmerl.hrl"))

  @max_svg_bytes 5 * 1024 * 1024
  @max_elements 2_000

  @allowed_tags MapSet.new(~w(
    svg g defs path rect circle ellipse line polyline polygon text tspan
    marker title desc linearGradient radialGradient stop clipPath
  ))

  @forbidden_tags MapSet.new(~w(
    script foreignObject iframe object embed audio video animate animateTransform
    animateMotion set link a image feImage use
  ))

  @allowed_attrs MapSet.new(~w(
    xmlns version viewBox width height preserveAspectRatio
    id class x y x1 y1 x2 y2 cx cy r rx ry width height d points dx dy
    fill fill-opacity fill-rule stroke stroke-width stroke-opacity stroke-dasharray
    stroke-dashoffset stroke-linecap stroke-linejoin stroke-miterlimit opacity
    transform font-family font-size font-weight font-style text-anchor
    dominant-baseline alignment-baseline letter-spacing word-spacing
    marker-start marker-mid marker-end markerWidth markerHeight refX refY orient
    offset stop-color stop-opacity gradientUnits gradientTransform clip-path
    clip-rule rx ry
  ))

  # xmerl also turns the xmlns value into an atom, so it is dropped before
  # parsing and re-added to the root element afterwards.
  @parsed_attrs MapSet.delete(@allowed_attrs, "xmlns")

  @doc """
  Validates and re-serializes an untrusted SVG binary, stripping dangerous
  elements/attributes and rejecting DTD/ENTITY declarations.
  """
  def sanitize_svg(svg) when is_binary(svg) do
    cond do
      byte_size(svg) == 0 ->
        {:error, :empty_svg}

      byte_size(svg) > @max_svg_bytes ->
        {:error, :too_large}

      not String.valid?(svg) ->
        {:error, :invalid_encoding}

      String.contains?(svg, <<0>>) ->
        {:error, :null_byte}

      Regex.match?(~r/<!(?:DOCTYPE|ENTITY)\b/i, svg) ->
        {:error, :forbidden_entity}

      Regex.match?(~r/&(?!(?:amp|lt|gt|quot|apos|#[0-9]{1,7}|#x[0-9a-fA-F]{1,6});)/, svg) ->
        {:error, :forbidden_entity}

      true ->
        # Unknown elements become <script>, which rebuild_element/2 drops with its children.
        with {:ok, guarded} <- NameGuard.neutralize_unknown(svg, @allowed_tags, @parsed_attrs, "script") do
          parse_and_rebuild_svg(guarded)
        else
          {:error, _} -> {:error, :malformed_svg}
        end
    end
  end

  def sanitize_svg(_), do: {:error, :invalid_svg}

  defp parse_and_rebuild_svg(svg) do
    svg =
      case svg do
        <<"\xEF\xBB\xBF", rest::binary>> -> rest
        other -> other
      end

    opts = [
      {:space, :preserve},
      {:quiet, true},
      {:fetch_fun, fn _uri, _state -> {:error, :external_entities_disabled} end}
    ]

    try do
      {doc, _rest} = :xmerl_scan.string(:binary.bin_to_list(svg), opts)

      if xmlElement(doc, :name) != :svg do
        {:error, :not_svg_root}
      else
        case rebuild_element(doc, 0) do
          {:ok, ["<", "svg" | rest]} ->
            {:ok, IO.iodata_to_binary([~s(<svg xmlns="http://www.w3.org/2000/svg") | rest])}

          {:error, reason} ->
            {:error, reason}
        end
      end
    catch
      _, _ -> {:error, :malformed_svg}
    end
  end

  defp rebuild_element(_rec, depth) when depth > 32, do: {:error, :depth_limit_exceeded}

  defp rebuild_element(rec, depth) when Record.is_record(rec, :xmlElement) do
    tag = rec |> xmlElement(:name) |> Atom.to_string()

    cond do
      MapSet.member?(@forbidden_tags, tag) ->
        {:ok, []}

      not MapSet.member?(@allowed_tags, tag) ->
        {:ok, []}

      true ->
        attrs =
          rec
          |> xmlElement(:attributes)
          |> Enum.flat_map(fn attr ->
            name = attr |> xmlAttribute(:name) |> Atom.to_string()
            val = attr |> xmlAttribute(:value) |> to_string()

            if safe_attr?(name, val) do
              [[" ", name, "=\"", escape_attr(val), "\""]]
            else
              []
            end
          end)

        children_result =
          rec
          |> xmlElement(:content)
          |> Enum.reduce_while({:ok, []}, fn child, {:ok, acc} ->
            cond do
              Record.is_record(child, :xmlElement) ->
                case rebuild_element(child, depth + 1) do
                  {:ok, []} -> {:cont, {:ok, acc}}
                  {:ok, io} -> {:cont, {:ok, [io | acc]}}
                  {:error, reason} -> {:halt, {:error, reason}}
                end

              Record.is_record(child, :xmlText) ->
                text = child |> xmlText(:value) |> to_string()
                {:cont, {:ok, [escape_text(text) | acc]}}

              true ->
                {:cont, {:ok, acc}}
            end
          end)

        case children_result do
          {:ok, []} ->
            {:ok, ["<", tag, attrs, "/>"]}

          {:ok, rev_children} ->
            {:ok, ["<", tag, attrs, ">", Enum.reverse(rev_children), "</", tag, ">"]}

          {:error, reason} ->
            {:error, reason}
        end
    end
  end

  defp safe_attr?(name, val) do
    lower_name = String.downcase(name)
    lower_val = String.downcase(val)

    cond do
      String.starts_with?(lower_name, "on") -> false
      lower_name in ["href", "xlink:href", "src", "style"] -> false
      not MapSet.member?(@allowed_attrs, name) -> false
      String.contains?(lower_val, "javascript:") -> false
      String.contains?(lower_val, "expression(") -> false
      Regex.match?(~r/url\(\s*['"]?(?!#)/i, val) -> false
      true -> true
    end
  end

  # ---------------------------------------------------------------------------
  # Lightweight .excalidraw JSON -> static SVG converter
  # ---------------------------------------------------------------------------

  @doc """
  Converts an untrusted `.excalidraw` JSON export into a clean, self-contained,
  light/dark-aware static SVG binary.
  """
  def excalidraw_to_svg(json_bytes) when is_binary(json_bytes) do
    if byte_size(json_bytes) > @max_svg_bytes do
      {:error, :too_large}
    else
      with {:ok, %{"elements" => elements}} when is_list(elements) <- Jason.decode(json_bytes) do
        active =
          elements
          |> Enum.filter(fn el -> is_map(el) and el["isDeleted"] != true end)
          |> Enum.take(@max_elements)

        if active == [] do
          {:error, :empty_excalidraw}
        else
          render_excalidraw_svg(active)
        end
      else
        {:ok, _} -> {:error, :invalid_excalidraw}
        {:error, _} -> {:error, :invalid_json}
      end
    end
  end

  def excalidraw_to_svg(_), do: {:error, :invalid_excalidraw}

  defp render_excalidraw_svg(elements) do
    {min_x, min_y, max_x, max_y} = compute_bounds(elements)
    pad = 24.0
    vx = Float.round(min_x - pad, 1)
    vy = Float.round(min_y - pad, 1)
    vw = Float.round(max(max_x - min_x + pad * 2, 120.0), 1)
    vh = Float.round(max(max_y - min_y + pad * 2, 80.0), 1)

    body = Enum.map(elements, &render_element/1)

    svg =
      [
        ~s(<svg xmlns="http://www.w3.org/2000/svg" viewBox="#{vx} #{vy} #{vw} #{vh}" width="#{vw}" height="#{vh}">),
        ~s(<defs><marker id="ex-arrow" viewBox="0 0 10 10" refX="8" refY="5" markerWidth="6" markerHeight="6" orient="auto-start-reverse"><path d="M 0 0 L 10 5 L 0 10 z" fill="#44403c"/></marker></defs>),
        body,
        "</svg>"
      ]
      |> IO.iodata_to_binary()

    {:ok, svg}
  end

  defp compute_bounds(elements) do
    Enum.reduce(elements, {nil, nil, nil, nil}, fn el, {min_x, min_y, max_x, max_y} ->
      x = num(el["x"], 0.0)
      y = num(el["y"], 0.0)
      w = num(el["width"], 0.0)
      h = num(el["height"], 0.0)

      {x1, y1, x2, y2} =
        case el["points"] do
          pts when is_list(pts) and pts != [] ->
            xs = Enum.map(pts, fn p -> x + num(elem_at(p, 0), 0.0) end)
            ys = Enum.map(pts, fn p -> y + num(elem_at(p, 1), 0.0) end)
            {Enum.min(xs), Enum.min(ys), Enum.max(xs), Enum.max(ys)}

          _ ->
            {min(x, x + w), min(y, y + h), max(x, x + w), max(y, y + h)}
        end

      {
        if(is_nil(min_x), do: x1, else: min(min_x, x1)),
        if(is_nil(min_y), do: y1, else: min(min_y, y1)),
        if(is_nil(max_x), do: x2, else: max(max_x, x2)),
        if(is_nil(max_y), do: y2, else: max(max_y, y2))
      }
    end)
  end

  defp render_element(%{"type" => "rectangle"} = el) do
    x = num(el["x"], 0.0)
    y = num(el["y"], 0.0)
    w = abs(num(el["width"], 0.0))
    h = abs(num(el["height"], 0.0))
    rx = if el["roundness"], do: "8", else: "0"

    ~s(<rect x="#{fmt(x)}" y="#{fmt(y)}" width="#{fmt(w)}" height="#{fmt(h)}" rx="#{rx}" #{stroke_fill_attrs(el)}/>)
  end

  defp render_element(%{"type" => "ellipse"} = el) do
    cx = num(el["x"], 0.0) + num(el["width"], 0.0) / 2.0
    cy = num(el["y"], 0.0) + num(el["height"], 0.0) / 2.0
    rx = abs(num(el["width"], 0.0)) / 2.0
    ry = abs(num(el["height"], 0.0)) / 2.0

    ~s(<ellipse cx="#{fmt(cx)}" cy="#{fmt(cy)}" rx="#{fmt(rx)}" ry="#{fmt(ry)}" #{stroke_fill_attrs(el)}/>)
  end

  defp render_element(%{"type" => "diamond"} = el) do
    x = num(el["x"], 0.0)
    y = num(el["y"], 0.0)
    w = num(el["width"], 0.0)
    h = num(el["height"], 0.0)
    pts = "#{fmt(x + w / 2)},#{fmt(y)} #{fmt(x + w)},#{fmt(y + h / 2)} #{fmt(x + w / 2)},#{fmt(y + h)} #{fmt(x)},#{fmt(y + h / 2)}"

    ~s(<polygon points="#{pts}" #{stroke_fill_attrs(el)}/>)
  end

  defp render_element(%{"type" => type, "points" => pts} = el)
       when type in ["line", "arrow", "freedraw"] and is_list(pts) and pts != [] do
    x = num(el["x"], 0.0)
    y = num(el["y"], 0.0)

    d =
      pts
      |> Enum.with_index()
      |> Enum.map_join(" ", fn {pt, idx} ->
        cmd = if idx == 0, do: "M", else: "L"
        "#{cmd} #{fmt(x + num(elem_at(pt, 0), 0.0))} #{fmt(y + num(elem_at(pt, 1), 0.0))}"
      end)

    marker = if type == "arrow", do: ~s{ marker-end="url(#ex-arrow)"}, else: ""
    stroke = safe_color(el["strokeColor"], "#1c1917")
    sw = max(num(el["strokeWidth"], 1.5), 0.5)
    dash = dash_attr(el["strokeStyle"])

    ~s(<path d="#{d}" fill="none" stroke="#{stroke}" stroke-width="#{fmt(sw)}" stroke-linecap="round" stroke-linejoin="round"#{dash}#{marker}/>)
  end

  defp render_element(%{"type" => "text", "text" => text} = el) when is_binary(text) do
    x = num(el["x"], 0.0)
    y = num(el["y"], 0.0)
    fs = max(num(el["fontSize"], 16.0), 8.0)
    color = safe_color(el["strokeColor"], "#1c1917")
    lines = String.split(text, "\n")
    line_h = fs * 1.25

    tspans =
      lines
      |> Enum.with_index()
      |> Enum.map(fn {line, idx} ->
        ly = fmt(y + fs + idx * line_h)
        ~s(<tspan x="#{fmt(x)}" y="#{ly}">#{escape_text(line)}</tspan>)
      end)

    [
      ~s(<text font-family="ui-rounded, -apple-system, BlinkMacSystemFont, sans-serif" font-size="#{fmt(fs)}" fill="#{color}">),
      tspans,
      "</text>"
    ]
  end

  defp render_element(_), do: []

  defp stroke_fill_attrs(el) do
    stroke = safe_color(el["strokeColor"], "#1c1917")
    bg = el["backgroundColor"]
    fill = if bg in [nil, "", "transparent"], do: "none", else: safe_color(bg, "none")
    sw = max(num(el["strokeWidth"], 1.5), 0.5)
    opacity = min(max(num(el["opacity"], 100.0) / 100.0, 0.0), 1.0)
    dash = dash_attr(el["strokeStyle"])

    ~s(fill="#{fill}" stroke="#{stroke}" stroke-width="#{fmt(sw)}" opacity="#{fmt(opacity)}" stroke-linecap="round" stroke-linejoin="round"#{dash})
  end

  defp dash_attr("dashed"), do: ~s( stroke-dasharray="8 6")
  defp dash_attr("dotted"), do: ~s( stroke-dasharray="2 5")
  defp dash_attr(_), do: ""

  defp safe_color(val, default) when is_binary(val) do
    trimmed = String.trim(val)

    if Regex.match?(~r/^#[0-9a-fA-F]{3,8}$/, trimmed) or trimmed in ["none", "transparent", "currentColor"] do
      trimmed
    else
      default
    end
  end

  defp safe_color(_, default), do: default

  defp num(v, _default) when is_integer(v), do: v * 1.0
  defp num(v, _default) when is_float(v), do: v
  defp num(_, default), do: default

  defp fmt(v) when is_float(v), do: :erlang.float_to_binary(v, decimals: 1)
  defp fmt(v), do: to_string(v)

  defp elem_at([a | _], 0), do: a
  defp elem_at([_, b | _], 1), do: b
  defp elem_at(_, _), do: 0.0

  defp escape_attr(str) do
    str
    |> String.replace("&", "&amp;")
    |> String.replace("\"", "&quot;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end

  defp escape_text(str) do
    str
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end
end
