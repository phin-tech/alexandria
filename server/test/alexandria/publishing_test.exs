defmodule Alexandria.PublishingTest do
  use Alexandria.DataCase, async: false

  @moduletag :db

  alias Alexandria.{Accounts, Documents, Publishing}

  @example_path Path.expand("../../../spec/examples/istio-migration.xml", __DIR__)

  setup do
    old_renderer = Application.get_env(:alexandria, :renderer_adapter)
    Application.put_env(:alexandria, :renderer_adapter, Alexandria.Test.MockRenderer)

    tmp_dir = Path.join(System.tmp_dir!(), "alex_pub_test_#{System.unique_integer([:positive])}")
    old_storage = Application.get_env(:alexandria, :storage_dir)
    Application.put_env(:alexandria, :storage_dir, tmp_dir)

    on_exit(fn ->
      File.rm_rf!(tmp_dir)
      if old_renderer, do: Application.put_env(:alexandria, :renderer_adapter, old_renderer)
      if old_storage, do: Application.put_env(:alexandria, :storage_dir, old_storage)
    end)

    {:ok, owner} = Accounts.register_user(%{email: "owner@example.com", password: "password123"})
    {:ok, other} = Accounts.register_user(%{email: "other@example.com", password: "password123"})
    {:ok, owner: owner, other: other, xml: File.read!(@example_path)}
  end

  test "publishes immutable versions with manifest matching schema and enforces authz", %{
    owner: owner,
    other: other,
    xml: xml
  } do
    assert {:ok, %{document: doc, version: v1, manifest: manifest}} =
             Publishing.publish_new(owner, %{
               "xml" => xml,
               "visibility" => "private",
               "provenance" => %{"agent" => "researcher", "model" => "test-model"},
               "context" => [
                 %{"label" => "Constraint", "kind" => "constraint", "content" => "No sidecars"}
               ]
             })

    assert doc.latest_version == 1
    assert doc.visibility == "private"
    assert doc.slug == "istio-migration-proposal"
    assert Documents.public_id(doc) == "istio-migration-proposal"
    assert v1.version == 1
    assert manifest["manifest_version"] == "1.0"
    assert manifest["schema_version"] == "1.0"
    assert manifest["document_id"] == doc.id
    assert manifest["version"] == 1
    assert manifest["visibility"] == "private"
    assert manifest["provenance"] == %{"agent" => "researcher", "model" => "test-model"}
    assert is_binary(manifest["rendered_sha256"])

    # Authz: private doc visible only to owner
    assert Documents.can_read?(owner, doc)
    refute Documents.can_read?(other, doc)
    refute Documents.can_read?(nil, doc)

    # Publish version 2
    v2_xml = String.replace(xml, "Istio Migration Proposal", "Istio Migration Proposal v2")
    assert {:ok, %{document: doc2, version: v2}} = Publishing.publish_version(owner, doc, %{"xml" => v2_xml})
    assert doc2.latest_version == 2
    assert v2.version == 2

    # Version 1 remains immutable
    assert {:ok, v1_xml} = Documents.read_artifact(v1.xml_key)
    assert v1_xml =~ "<title>Istio Migration Proposal</title>"
    assert {:ok, v2_stored_xml} = Documents.read_artifact(v2.xml_key)
    assert v2_stored_xml =~ "<title>Istio Migration Proposal v2</title>"

    # Other user cannot publish new version
    assert {:error, :forbidden} = Publishing.publish_version(other, doc2, %{"xml" => v2_xml})
  end
end
