defmodule Alexandria.Renderer.NodeAdapterTest do
  use ExUnit.Case, async: true

  alias Alexandria.Renderer.NodeAdapter
  alias Alexandria.XML.Validator

  @example_xml Path.expand("../../../../spec/examples/istio-migration.xml", __DIR__)
  @renderer_cli Path.expand("../../../../renderer/dist/cli.js", __DIR__)

  test "gracefully returns error when cli path is missing" do
    ast = %{"version" => "1.0", "id" => "doc-1", "title" => "Hello", "sections" => [], "references" => []}
    assert {:error, {:renderer_cli_not_found, _}} =
             NodeAdapter.render(ast, nil, cli_path: "/nonexistent/cli.js")
  end

  test "gracefully returns error when node binary is missing" do
    ast = %{"version" => "1.0", "id" => "doc-1", "title" => "Hello", "sections" => [], "references" => []}
    assert {:error, {:node_not_found, _}} =
             NodeAdapter.render(ast, nil, node_bin: "/nonexistent/node")
  end

  @tag skip: if(File.regular?(@renderer_cli), do: false, else: "renderer/dist/cli.js is not built")
  test "renders real HTML with the built renderer" do
    assert {:ok, %{ast: ast}} = @example_xml |> File.read!() |> Validator.validate()
    assert {:ok, html} = NodeAdapter.render(ast, nil, cli_path: @renderer_cli, asset_base_url: "/assets/")
    assert html =~ "Istio Migration Proposal"
    assert html =~ "<html" or html =~ "<article"
  end
end
