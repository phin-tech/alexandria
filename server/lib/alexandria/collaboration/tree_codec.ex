defmodule Alexandria.Collaboration.TreeCodec do
  @moduledoc """
  Bidirectional bridge between Alexandria AST/XML v1.0 and `Grove.Tree` CRDT.

  Follows Grove's documented architecture: plain JSON maps are persisted to
  PostgreSQL while live collaborative editing, cycle-free moves, operation
  history, and undo/redo execute inside `Grove.Tree`.
  """

  alias Alexandria.XML.{Incorporator, Validator}
  alias Grove.{Node, Tree}

  @root_id "__document__"

  @block_types ~w(section paragraph list comparison code figure table chart callout definition quote)

  def root_id, do: @root_id
  def block_types, do: @block_types

  # ---------------------------------------------------------------------------
  # AST v1.0 -> Grove.Tree
  # ---------------------------------------------------------------------------

  @doc """
  Builds a fresh `Grove.Tree` from a normalized Alexandria Document AST v1.0.
  """
  def ast_to_tree(ast, replica_id \\ "server") when is_map(ast) do
    meta = Map.get(ast, "meta") || %{}

    root_attrs = %{
      "doc_id" => ast["id"] || "document",
      "lang" => ast["lang"] || "en",
      "title" => ast["title"] || "Untitled Document",
      "subtitle" => ast["subtitle"] || "",
      "summary_text" => flatten_inlines(ast["summary"] || []),
      "status" => meta["status"] || "draft",
      "authors" => meta["authors"] || [],
      "tags" => meta["tags"] || [],
      "created" => meta["created"],
      "updated" => meta["updated"],
      "references" => ast["references"] || []
    }

    tree =
      Tree.new(replica_id)
      |> Tree.put_node(Node.new(@root_id, :document, attrs: root_attrs))

    ast
    |> Map.get("sections", [])
    |> Enum.reduce(tree, fn section, acc ->
      insert_ast_node(acc, section, @root_id)
    end)
  end

  defp add_child_node(tree, node, parent_id, opts \\ []) do
    tree = Tree.put_node(tree, node, opts)

    Tree.update_node(tree, parent_id, fn parent ->
      Node.add_child(parent, node.id)
    end)
  end

  defp insert_ast_node(tree, %{"type" => "section"} = sec, parent_id) do
    id = sec["id"] || gen_id("sec")
    node = Node.new(id, :section, parent_id: parent_id, attrs: %{"heading" => sec["heading"] || "Untitled Section"})
    tree = add_child_node(tree, node, parent_id)

    Enum.reduce(sec["children"] || [], tree, fn child, acc ->
      insert_ast_node(acc, child, id)
    end)
  end

  defp insert_ast_node(tree, %{"type" => type} = block, parent_id) when type in @block_types do
    id = block["id"] || gen_id(type)
    attrs = block_to_attrs(type, block)
    node = Node.new(id, String.to_atom(type), parent_id: parent_id, attrs: attrs)
    add_child_node(tree, node, parent_id)
  end

  defp insert_ast_node(tree, _unknown, _parent_id), do: tree

  defp block_to_attrs("paragraph", b), do: %{"text" => flatten_inlines(b["children"] || [])}

  defp block_to_attrs("list", b) do
    %{
      "ordered" => !!b["ordered"],
      "items" => Enum.map(b["items"] || [], &flatten_inlines/1)
    }
  end

  defp block_to_attrs("comparison", b) do
    %{
      "label" => b["label"] || "",
      "plain" => flatten_inlines(b["plain"] || []),
      "technical" => flatten_inlines(b["technical"] || [])
    }
  end

  defp block_to_attrs("code", b) do
    %{
      "language" => b["language"] || "",
      "filename" => b["filename"] || "",
      "caption" => b["caption"] || "",
      "content" => b["content"] || ""
    }
  end

  defp block_to_attrs("figure", b) do
    diagram = b["diagram"] || %{}

    %{
      "src" => b["src"] || "",
      "alt" => b["alt"] || "Figure",
      "caption" => flatten_inlines(b["caption"] || []),
      "diagram_format" => diagram["format"] || "",
      "diagram_content" => diagram["content"] || ""
    }
  end

  defp block_to_attrs("table", b) do
    %{
      "caption" => b["caption"] || "",
      "columns" => b["columns"] || [],
      "rows" =>
        Enum.map(b["rows"] || [], fn row ->
          Enum.map(row, &flatten_inlines/1)
        end)
    }
  end

  defp block_to_attrs("chart", b) do
    %{
      "chart_type" => b["chart_type"] || "bar",
      "title" => b["title"] || "",
      "caption" => b["caption"] || "",
      "unit" => b["unit"] || "",
      "series" => b["series"] || []
    }
  end

  defp block_to_attrs("callout", b) do
    %{
      "kind" => b["kind"] || "note",
      "title" => b["title"] || "",
      "body" => (b["paragraphs"] || []) |> Enum.map(&flatten_inlines/1) |> Enum.join("\n\n")
    }
  end

  defp block_to_attrs("definition", b) do
    %{
      "term" => b["term"] || "",
      "meaning" => flatten_inlines(b["meaning"] || [])
    }
  end

  defp block_to_attrs("quote", b) do
    %{
      "body" => (b["paragraphs"] || []) |> Enum.map(&flatten_inlines/1) |> Enum.join("\n\n"),
      "attribution" => b["attribution"] || ""
    }
  end

  # ---------------------------------------------------------------------------
  # Persistence (plain JSON map <-> Grove.Tree)
  # ---------------------------------------------------------------------------

  def tree_to_state(%Tree{} = tree) do
    root = Tree.get_node(tree, @root_id)
    attrs = (root && root.attrs) || %{}

    sections =
      tree
      |> live_children(@root_id)
      |> Enum.map(&node_to_state(tree, &1))

    %{
      "root" => attrs,
      "sections" => sections
    }
  end

  def state_to_tree(data, replica_id \\ "server")

  def state_to_tree(%{"root" => root_attrs, "sections" => sections}, replica_id) do
    tree =
      Tree.new(replica_id)
      |> Tree.put_node(Node.new(@root_id, :document, attrs: root_attrs || %{}))

    Enum.reduce(sections || [], tree, fn node_map, acc ->
      restore_node(acc, node_map, @root_id)
    end)
  end

  def state_to_tree(other, replica_id), do: ast_to_tree(other || %{}, replica_id)

  defp node_to_state(tree, %Node{id: id, type: type, attrs: attrs}) do
    base = %{
      "id" => id,
      "type" => to_string(type),
      "attrs" => attrs || %{}
    }

    if type == :section do
      children =
        tree
        |> live_children(id)
        |> Enum.map(&node_to_state(tree, &1))

      Map.put(base, "children", children)
    else
      base
    end
  end

  defp restore_node(tree, %{"id" => id, "type" => type_str, "attrs" => attrs} = map, parent_id) do
    if type_str in @block_types do
      type = String.to_atom(type_str)
      tree = add_child_node(tree, Node.new(id, type, parent_id: parent_id, attrs: attrs || %{}), parent_id)

      if type == :section do
        Enum.reduce(map["children"] || [], tree, fn child, acc ->
          restore_node(acc, child, id)
        end)
      else
        tree
      end
    else
      tree
    end
  end

  defp restore_node(tree, _other, _parent_id), do: tree

  # ---------------------------------------------------------------------------
  # Collaborative Operations (executed on Grove.Tree)
  # ---------------------------------------------------------------------------

  @doc """
  Applies a single structured collaborative operation to a `Grove.Tree`.

  Supported ops: `update_text`, `update_props`, `insert_block`, `move_node`,
  `delete_node`, `undo`, `redo`.
  """
  def apply_op(%Tree{} = tree, op, meta \\ %{}) when is_map(op) do
    kind = op["op"] || op[:op]

    case kind do
      "update_text" -> do_update_text(tree, op, meta)
      "update_props" -> do_update_props(tree, op, meta)
      "insert_block" -> do_insert_block(tree, op, meta)
      "move_node" -> do_move_node(tree, op, meta)
      "delete_node" -> do_delete_node(tree, op, meta)
      "undo" -> Tree.undo(tree)
      "redo" -> Tree.redo(tree)
      _ -> {:error, :unknown_op}
    end
  end

  defp do_update_text(tree, op, meta) do
    node_id = op["node_id"] || op[:node_id]
    text = op["text"] || op[:text]

    if not is_binary(node_id) or not is_binary(text) do
      {:error, :invalid_arguments}
    else
      case Tree.get_node(tree, node_id) do
        nil ->
          {:error, :node_not_found}

        %Node{deleted?: true} ->
          {:error, :node_deleted}

        %Node{type: type} ->
          field = primary_text_field(type)

          updated =
            Tree.update_node(
              tree,
              node_id,
              fn node -> Node.update_attrs(node, %{field => text}) end,
              meta: meta
            )

          {:ok, updated}
      end
    end
  end

  defp do_update_props(tree, op, meta) do
    node_id = op["node_id"] || op[:node_id] || @root_id
    props = op["props"] || op[:props]

    if not is_binary(node_id) or not is_map(props) do
      {:error, :invalid_arguments}
    else
      case Tree.get_node(tree, node_id) do
        nil ->
          {:error, :node_not_found}

        %Node{deleted?: true} ->
          {:error, :node_deleted}

        _node ->
          clean = Map.new(props, fn {k, v} -> {to_string(k), v} end)

          updated =
            Tree.update_node(
              tree,
              node_id,
              fn node -> Node.update_attrs(node, clean) end,
              meta: meta
            )

          {:ok, updated}
      end
    end
  end

  defp do_insert_block(tree, op, meta) do
    type_str = op["block_type"] || op[:block_type] || "paragraph"
    raw_parent = op["parent_id"] || op[:parent_id]
    props = op["props"] || op[:props] || %{}
    text = op["text"] || op[:text]

    cond do
      type_str not in @block_types ->
        {:error, :invalid_block_type}

      true ->
        parent_id = resolve_parent_id(tree, type_str, raw_parent)

        case parent_id do
          nil ->
            {:error, :parent_not_found}

          pid ->
            id =
              case op["node_id"] || op[:node_id] do
                s when is_binary(s) and s != "" -> sanitize_id(s)
                _ -> gen_id(type_str)
              end

            if Tree.get_node(tree, id) != nil do
              {:error, :duplicate_node_id}
            else
              attrs = default_attrs(type_str, text, props)
              node = Node.new(id, String.to_atom(type_str), parent_id: pid, attrs: attrs)
              tree = add_child_node(tree, node, pid, meta: meta)

              case op["position"] || op[:position] do
                "first" -> {:ok, Tree.move_node(tree, id, pid, position: :first)}
                _ -> {:ok, tree}
              end
            end
        end
    end
  end

  defp do_move_node(tree, op, _meta) do
    node_id = op["node_id"] || op[:node_id]
    raw_parent = op["parent_id"] || op[:parent_id]
    direction = op["direction"] || op[:direction]

    cond do
      not is_binary(node_id) ->
        {:error, :invalid_arguments}

      direction in ["up", "down"] ->
        move_sibling(tree, node_id, direction)

      true ->
        new_parent = if raw_parent in [nil, ""], do: @root_id, else: raw_parent

        move_opts =
          cond do
            is_binary(op["after"] || op[:after]) -> [after: op["after"] || op[:after]]
            is_binary(op["before"] || op[:before]) -> [before: op["before"] || op[:before]]
            op["position"] in ["first", :first] -> [position: :first]
            true -> []
          end

        case Tree.move_node(tree, node_id, new_parent, move_opts) do
          %Tree{} = updated -> {:ok, updated}
          {:error, reason} -> {:error, reason}
        end
    end
  end

  defp move_sibling(tree, node_id, direction) do
    with %Node{parent_id: pid} when is_binary(pid) <- Tree.get_node(tree, node_id) do
      siblings = live_children(tree, pid) |> Enum.map(& &1.id)
      idx = Enum.find_index(siblings, &(&1 == node_id))

      cond do
        is_nil(idx) ->
          {:error, :node_not_found}

        direction == "up" and idx == 0 ->
          {:ok, tree}

        direction == "up" ->
          prev_id = Enum.at(siblings, idx - 1)
          {:ok, Tree.move_node(tree, node_id, pid, before: prev_id)}

        direction == "down" and idx >= length(siblings) - 1 ->
          {:ok, tree}

        direction == "down" ->
          next_id = Enum.at(siblings, idx + 1)
          {:ok, Tree.move_node(tree, node_id, pid, after: next_id)}
      end
    else
      _ -> {:error, :node_not_found}
    end
  end

  defp do_delete_node(tree, op, meta) do
    node_id = op["node_id"] || op[:node_id]

    cond do
      not is_binary(node_id) or node_id == @root_id ->
        {:error, :cannot_delete_root}

      Tree.get_node(tree, node_id) == nil ->
        {:error, :node_not_found}

      true ->
        updated = Tree.update_node(tree, node_id, &Node.delete/1, meta: meta)
        {:ok, updated}
    end
  end

  # ---------------------------------------------------------------------------
  # Queries & Outline Projection for LiveView Editor
  # ---------------------------------------------------------------------------

  def live_children(%Tree{} = tree, parent_id) do
    tree
    |> Tree.children(parent_id)
    |> Enum.filter(fn
      %Node{} = n -> not Node.deleted?(n)
      id when is_binary(id) ->
        case Tree.get_node(tree, id) do
          %Node{} = n -> not Node.deleted?(n)
          _ -> false
        end
    end)
    |> Enum.map(fn
      %Node{} = n -> n
      id when is_binary(id) -> Tree.get_node(tree, id)
    end)
  end

  def root_attrs(%Tree{} = tree) do
    case Tree.get_node(tree, @root_id) do
      %Node{attrs: attrs} when is_map(attrs) -> attrs
      _ -> %{}
    end
  end

  def outline(%Tree{} = tree) do
    tree
    |> live_children(@root_id)
    |> Enum.flat_map(&flatten_outline(tree, &1, 0))
  end

  defp flatten_outline(tree, %Node{id: id, type: type, parent_id: pid, attrs: attrs}, depth) do
    entry = %{
      id: id,
      type: to_string(type),
      parent_id: pid,
      depth: depth,
      attrs: attrs || %{}
    }

    if type == :section do
      children =
        tree
        |> live_children(id)
        |> Enum.flat_map(&flatten_outline(tree, &1, depth + 1))

      [entry | children]
    else
      [entry]
    end
  end

  def recent_history(%Tree{} = tree, limit \\ 12) do
    tree
    |> Tree.history()
    |> Enum.take(limit)
    |> Enum.map(fn entry ->
      meta = Tree.operation_meta(entry.operation) || %{}

      %{
        "op" => to_string(entry.operation),
        "node_ids" => entry.node_ids || [],
        "actor" => meta[:actor] || meta["actor"] || meta[:email] || meta["email"] || "system",
        "agent" => meta[:agent] || meta["agent"]
      }
    end)
  rescue
    _ -> []
  end

  # ---------------------------------------------------------------------------
  # Grove.Tree -> Entity-Safe Semantic XML v1.0 & Validation
  # ---------------------------------------------------------------------------

  def tree_to_xml(%Tree{} = tree) do
    root = root_attrs(tree)
    lang = esc(root["lang"] || "en")
    doc_id = esc(root["doc_id"] || "document")
    title = esc(root["title"] || "Untitled Document")
    subtitle = root["subtitle"]
    summary = root["summary_text"]
    authors = List.wrap(root["authors"])
    tags = List.wrap(root["tags"])
    status = root["status"]
    refs = List.wrap(root["references"])

    sections_xml =
      tree
      |> live_children(@root_id)
      |> Enum.map_join("\n", &node_to_xml(tree, &1, 1))

    meta_parts =
      [
        Enum.map_join(authors, "", fn a -> "    <author>#{esc(a)}</author>\n" end),
        Enum.map_join(tags, "", fn t -> "    <tag>#{esc(t)}</tag>\n" end),
        if(status in ~w(draft review published archived), do: "    <status>#{status}</status>\n", else: ""),
        if(is_binary(root["created"]) and root["created"] != "", do: "    <created>#{esc(root["created"])}</created>\n", else: "")
      ]
      |> Enum.join("")

    refs_xml =
      if refs == [] do
        ""
      else
        items =
          Enum.map_join(refs, "\n", fn r ->
            [
              "    <reference id=\"#{esc(r["id"] || "ref")}\">",
              "<title>#{esc(r["title"] || "")}</title>",
              if(present?(r["authors"]), do: "<authors>#{esc(r["authors"])}</authors>", else: ""),
              if(present?(r["url"]), do: "<url>#{esc(r["url"])}</url>", else: ""),
              if(present?(r["year"]), do: "<year>#{esc(r["year"])}</year>", else: ""),
              if(present?(r["note"]), do: "<note>#{esc(r["note"])}</note>", else: ""),
              "</reference>"
            ]
            |> Enum.join("")
          end)

        "\n  <references id=\"refs\">\n#{items}\n  </references>"
      end

    [
      ~s(<?xml version="1.0" encoding="UTF-8"?>),
      ~s(<document version="1.0" id="#{doc_id}" lang="#{lang}">),
      "  <title>#{title}</title>",
      if(present?(subtitle), do: "  <subtitle>#{esc(subtitle)}</subtitle>", else: nil),
      if(present?(summary), do: "  <summary>#{esc(summary)}</summary>", else: nil),
      if(meta_parts != "", do: "  <meta>\n#{meta_parts}  </meta>", else: nil),
      sections_xml,
      if(refs_xml != "", do: refs_xml, else: nil),
      "</document>\n"
    ]
    |> Enum.reject(&is_nil/1)
    |> Enum.join("\n")
  end

  def validate_tree(%Tree{} = tree) do
    xml = tree_to_xml(tree)

    case Validator.validate(xml) do
      {:ok, validated} -> {:ok, %{xml: xml, validated: validated}}
      {:error, errors} -> {:error, %{xml: xml, errors: errors}}
    end
  end

  defp node_to_xml(tree, %Node{id: id, type: :section, attrs: attrs}, depth) do
    pad = String.duplicate("  ", depth)
    heading = esc(attrs["heading"] || "Untitled Section")

    children_xml =
      tree
      |> live_children(id)
      |> Enum.map_join("\n", &node_to_xml(tree, &1, depth + 1))

    if children_xml == "" do
      "#{pad}<section id=\"#{esc(id)}\">\n#{pad}  <heading>#{heading}</heading>\n#{pad}</section>"
    else
      "#{pad}<section id=\"#{esc(id)}\">\n#{pad}  <heading>#{heading}</heading>\n#{children_xml}\n#{pad}</section>"
    end
  end

  defp node_to_xml(_tree, %Node{id: id, type: :paragraph, attrs: a}, d) do
    "#{indent(d)}<paragraph id=\"#{esc(id)}\">#{esc(a["text"] || "")}</paragraph>"
  end

  defp node_to_xml(_tree, %Node{id: id, type: :list, attrs: a}, d) do
    ordered = if a["ordered"], do: "true", else: "false"
    items = Enum.map_join(List.wrap(a["items"]), "", fn it -> "#{indent(d + 1)}<item>#{esc(it)}</item>\n" end)
    "#{indent(d)}<list id=\"#{esc(id)}\" ordered=\"#{ordered}\">\n#{items}#{indent(d)}</list>"
  end

  defp node_to_xml(_tree, %Node{id: id, type: :comparison, attrs: a}, d) do
    label_attr = if present?(a["label"]), do: ~s( label="#{esc(a["label"])}"), else: ""

    "#{indent(d)}<comparison id=\"#{esc(id)}\"#{label_attr}>\n" <>
      "#{indent(d + 1)}<plain>#{esc(a["plain"] || "")}</plain>\n" <>
      "#{indent(d + 1)}<technical>#{esc(a["technical"] || "")}</technical>\n" <>
      "#{indent(d)}</comparison>"
  end

  defp node_to_xml(_tree, %Node{id: id, type: :code, attrs: a}, d) do
    attrs_str =
      [
        if(present?(a["language"]), do: ~s( language="#{esc(a["language"])}"), else: ""),
        if(present?(a["filename"]), do: ~s( filename="#{esc(a["filename"])}"), else: ""),
        if(present?(a["caption"]), do: ~s( caption="#{esc(a["caption"])}"), else: "")
      ]
      |> Enum.join("")

    "#{indent(d)}<code id=\"#{esc(id)}\"#{attrs_str}>#{esc(a["content"] || "")}</code>"
  end

  defp node_to_xml(_tree, %Node{id: id, type: :figure, attrs: a}, d) do
    src_attr = if present?(a["src"]), do: ~s( src="#{esc(a["src"])}"), else: ""
    alt_attr = ~s( alt="#{esc(a["alt"] || "Figure")}")
    diag =
      if present?(a["diagram_content"]) do
        fmt = if a["diagram_format"] in ~w(ascii mermaid dot), do: a["diagram_format"], else: "ascii"
        "\n#{indent(d + 1)}<diagram format=\"#{fmt}\">#{esc(a["diagram_content"])}</diagram>"
      else
        ""
      end

    cap = if present?(a["caption"]), do: "\n#{indent(d + 1)}<caption>#{esc(a["caption"])}</caption>", else: ""
    "#{indent(d)}<figure id=\"#{esc(id)}\"#{src_attr}#{alt_attr}>#{diag}#{cap}\n#{indent(d)}</figure>"
  end

  defp node_to_xml(_tree, %Node{id: id, type: :table, attrs: a}, d) do
    cap = if present?(a["caption"]), do: "#{indent(d + 1)}<caption>#{esc(a["caption"])}</caption>\n", else: ""
    cols =
      Enum.map_join(List.wrap(a["columns"]), "", fn c ->
        align = if c["align"] in ~w(left center right), do: c["align"], else: "left"
        "#{indent(d + 2)}<column align=\"#{align}\">#{esc(c["label"] || "")}</column>\n"
      end)

    rows =
      Enum.map_join(List.wrap(a["rows"]), "", fn row ->
        cells = Enum.map_join(List.wrap(row), "", fn cell -> "<cell>#{esc(cell)}</cell>" end)
        "#{indent(d + 1)}<row>#{cells}</row>\n"
      end)

    "#{indent(d)}<table id=\"#{esc(id)}\">\n#{cap}#{indent(d + 1)}<columns>\n#{cols}#{indent(d + 1)}</columns>\n#{rows}#{indent(d)}</table>"
  end

  defp node_to_xml(_tree, %Node{id: id, type: :chart, attrs: a}, d) do
    ctype = if a["chart_type"] in ~w(bar line), do: a["chart_type"], else: "bar"
    unit = if present?(a["unit"]), do: ~s( unit="#{esc(a["unit"])}"), else: ""
    title = if present?(a["title"]), do: "#{indent(d + 1)}<title>#{esc(a["title"])}</title>\n", else: ""
    cap = if present?(a["caption"]), do: "#{indent(d + 1)}<caption>#{esc(a["caption"])}</caption>\n", else: ""

    series =
      Enum.map_join(List.wrap(a["series"]), "", fn s ->
        pts =
          Enum.map_join(List.wrap(s["points"]), "", fn p ->
            ~s(#{indent(d + 2)}<point label="#{esc(p["label"] || "")}" value="#{esc(to_string(p["value"] || 0))}"/>\n)
          end)

        ~s(#{indent(d + 1)}<series name="#{esc(s["name"] || "Series")}">\n#{pts}#{indent(d + 1)}</series>\n)
      end)

    "#{indent(d)}<chart id=\"#{esc(id)}\" type=\"#{ctype}\"#{unit}>\n#{title}#{cap}#{series}#{indent(d)}</chart>"
  end

  defp node_to_xml(_tree, %Node{id: id, type: :callout, attrs: a}, d) do
    kind = if a["kind"] in ~w(note tip warning caution important), do: a["kind"], else: "note"
    title = if present?(a["title"]), do: "#{indent(d + 1)}<title>#{esc(a["title"])}</title>\n", else: ""
    paras =
      (a["body"] || "")
      |> split_paragraphs()
      |> Enum.map_join("", fn p -> "#{indent(d + 1)}<paragraph>#{esc(p)}</paragraph>\n" end)

    "#{indent(d)}<callout id=\"#{esc(id)}\" kind=\"#{kind}\">\n#{title}#{paras}#{indent(d)}</callout>"
  end

  defp node_to_xml(_tree, %Node{id: id, type: :definition, attrs: a}, d) do
    "#{indent(d)}<definition id=\"#{esc(id)}\">\n" <>
      "#{indent(d + 1)}<term>#{esc(a["term"] || "Term")}</term>\n" <>
      "#{indent(d + 1)}<meaning>#{esc(a["meaning"] || "")}</meaning>\n" <>
      "#{indent(d)}</definition>"
  end

  defp node_to_xml(_tree, %Node{id: id, type: :quote, attrs: a}, d) do
    paras =
      (a["body"] || "")
      |> split_paragraphs()
      |> Enum.map_join("", fn p -> "#{indent(d + 1)}<paragraph>#{esc(p)}</paragraph>\n" end)

    attr = if present?(a["attribution"]), do: "#{indent(d + 1)}<attribution>#{esc(a["attribution"])}</attribution>\n", else: ""
    "#{indent(d)}<quote id=\"#{esc(id)}\">\n#{paras}#{attr}#{indent(d)}</quote>"
  end

  # ---------------------------------------------------------------------------
  # Helpers
  # ---------------------------------------------------------------------------

  defp primary_text_field(:section), do: "heading"
  defp primary_text_field(:code), do: "content"
  defp primary_text_field(:definition), do: "meaning"
  defp primary_text_field(:callout), do: "body"
  defp primary_text_field(:quote), do: "body"
  defp primary_text_field(:figure), do: "diagram_content"
  defp primary_text_field(_), do: "text"

  defp default_attrs("section", text, props), do: Map.merge(%{"heading" => text || "New Section"}, str_keys(props))
  defp default_attrs("paragraph", text, props), do: Map.merge(%{"text" => text || "New paragraph."}, str_keys(props))
  defp default_attrs("code", text, props), do: Map.merge(%{"language" => "text", "filename" => "", "caption" => "", "content" => text || ""}, str_keys(props))
  defp default_attrs("callout", text, props), do: Map.merge(%{"kind" => "note", "title" => "", "body" => text || "Note."}, str_keys(props))
  defp default_attrs("definition", text, props), do: Map.merge(%{"term" => "New Term", "meaning" => text || "Definition meaning."}, str_keys(props))
  defp default_attrs("quote", text, props), do: Map.merge(%{"body" => text || "Quote text.", "attribution" => ""}, str_keys(props))
  defp default_attrs("figure", text, props), do: Map.merge(%{"src" => "", "alt" => "Diagram", "caption" => "", "diagram_format" => "mermaid", "diagram_content" => text || "flowchart LR\n  A[Start] --> B[End]"}, str_keys(props))
  defp default_attrs("comparison", _text, props), do: Map.merge(%{"label" => "", "plain" => "Plain-English explanation.", "technical" => "Technical details."}, str_keys(props))
  defp default_attrs("list", text, props), do: Map.merge(%{"ordered" => false, "items" => if(present?(text), do: [text], else: ["First item"])}, str_keys(props))
  defp default_attrs(_, text, props), do: Map.merge(%{"text" => text || ""}, str_keys(props))

  defp resolve_parent_id(tree, "section", raw) when raw in [nil, "", @root_id], do: if(Tree.get_node(tree, @root_id), do: @root_id, else: nil)

  defp resolve_parent_id(tree, _block_type, raw) when raw in [nil, "", @root_id] do
    case live_children(tree, @root_id) |> Enum.filter(&(&1.type == :section)) |> List.last() do
      %Node{id: sid} -> sid
      nil -> nil
    end
  end

  defp resolve_parent_id(tree, _type, pid) when is_binary(pid) do
    case Tree.get_node(tree, pid) do
      %Node{type: type} when type in [:section, :document] -> pid
      _ -> nil
    end
  end

  defp flatten_inlines(nodes) when is_list(nodes) do
    nodes
    |> Enum.map(fn
      %{"text" => t} when is_binary(t) -> t
      %{"children" => ch} when is_list(ch) -> flatten_inlines(ch)
      _ -> ""
    end)
    |> Enum.join("")
    |> String.replace(~r/\s+/, " ")
    |> String.trim()
  end

  defp flatten_inlines(_), do: ""

  defp split_paragraphs(text) when is_binary(text) do
    text
    |> String.split(~r/\n\s*\n/)
    |> Enum.map(&String.trim/1)
    |> Enum.reject(&(&1 == ""))
    |> case do
      [] -> [""]
      list -> list
    end
  end

  defp str_keys(map) when is_map(map), do: Map.new(map, fn {k, v} -> {to_string(k), v} end)
  defp str_keys(_), do: %{}

  defp esc(val), do: val |> to_string() |> Incorporator.escape_xml()
  defp indent(n), do: String.duplicate("  ", n)
  defp present?(s) when is_binary(s), do: String.trim(s) != ""
  defp present?(_), do: false

  defp sanitize_id(s) do
    s
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9_-]+/, "-")
    |> String.trim("-")
    |> case do
      "" -> gen_id("node")
      clean -> String.slice(clean, 0, 64)
    end
  end

  defp gen_id(prefix) do
    "#{prefix}-#{Base.url_encode64(:crypto.strong_rand_bytes(4), padding: false) |> String.downcase() |> String.replace(~r/[^a-z0-9]/, "")}"
  end
end
