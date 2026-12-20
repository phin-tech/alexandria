defmodule Alexandria.Collaboration.TreeCodecTest do
  use ExUnit.Case, async: true

  alias Alexandria.Collaboration.TreeCodec
  alias Alexandria.XML.Validator

  @example_path Path.expand("../../../../spec/examples/istio-migration.xml", __DIR__)

  setup do
    xml = File.read!(@example_path)
    {:ok, %{ast: ast}} = Validator.validate(xml)
    {:ok, ast: ast}
  end

  test "round-trips example AST through Grove.Tree to valid XML v1.0", %{ast: ast} do
    tree = TreeCodec.ast_to_tree(ast, "test-replica")
    assert {:ok, %{validated: v}} = TreeCodec.validate_tree(tree)
    assert v.ast["title"] == "Istio Migration Proposal"
    assert length(v.ast["sections"]) == 3
  end

  test "supports update_text, insert_block, cycle-safe move_node, delete_node, undo/redo", %{ast: ast} do
    tree = TreeCodec.ast_to_tree(ast, "rep-a")

    # Edit text
    {:ok, tree} = TreeCodec.apply_op(tree, %{"op" => "update_text", "node_id" => "ns-label", "text" => "kind: Namespace\nmetadata:\n  name: billing"}, %{actor: "Alice"})
    assert {:ok, %{xml: xml}} = TreeCodec.validate_tree(tree)
    assert xml =~ "name: billing"

    # Insert new definition block
    {:ok, tree} = TreeCodec.apply_op(tree, %{
      "op" => "insert_block",
      "block_type" => "definition",
      "node_id" => "def-egwalker",
      "parent_id" => "overview",
      "text" => "Fast-path sequential CRDT replay algorithm.",
      "props" => %{"term" => "Eg-walker"}
    })
    assert {:ok, %{xml: xml2}} = TreeCodec.validate_tree(tree)
    assert xml2 =~ "Eg-walker"

    # Cycle-free move rejection (self-move)
    assert {:error, :self_move} = TreeCodec.apply_op(tree, %{"op" => "move_node", "node_id" => "overview", "parent_id" => "overview"})

    # Reorder sibling sections
    {:ok, moved} = TreeCodec.apply_op(tree, %{"op" => "move_node", "node_id" => "rollout", "direction" => "up"})
    ids = TreeCodec.live_children(moved, TreeCodec.root_id()) |> Enum.map(& &1.id)
    assert Enum.find_index(ids, &(&1 == "rollout")) < Enum.find_index(ids, &(&1 == "evaluation"))

    # Soft delete + undo restores block
    {:ok, deleted} = TreeCodec.apply_op(moved, %{"op" => "delete_node", "node_id" => "def-egwalker"})
    {:ok, %{xml: xml_del}} = TreeCodec.validate_tree(deleted)
    refute xml_del =~ "def-egwalker"

    {:ok, undone} = TreeCodec.apply_op(deleted, %{"op" => "undo"})
    {:ok, %{xml: xml_undo}} = TreeCodec.validate_tree(undone)
    assert xml_undo =~ "def-egwalker"

    # Redo removes again
    {:ok, redone} = TreeCodec.apply_op(undone, %{"op" => "redo"})
    {:ok, %{xml: xml_redo}} = TreeCodec.validate_tree(redone)
    refute xml_redo =~ "def-egwalker"
  end

  test "escapes untrusted XML characters inside collaborative text edits", %{ast: ast} do
    tree = TreeCodec.ast_to_tree(ast, "rep-xss")
    {:ok, tree} = TreeCodec.apply_op(tree, %{
      "op" => "insert_block",
      "block_type" => "paragraph",
      "parent_id" => "overview",
      "text" => "<script>alert('xss')</script> & \"quotes\""
    })
    assert {:ok, %{xml: xml}} = TreeCodec.validate_tree(tree)
    refute xml =~ "<script>"
    assert xml =~ "&lt;script&gt;"
  end
end
