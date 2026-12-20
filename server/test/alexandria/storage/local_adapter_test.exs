defmodule Alexandria.Storage.LocalAdapterTest do
  use ExUnit.Case, async: false

  alias Alexandria.Storage.LocalAdapter

  setup do
    tmp = Path.join(System.tmp_dir!(), "alex_storage_test_#{System.unique_integer([:positive])}")
    old = Application.get_env(:alexandria, :storage_dir)
    Application.put_env(:alexandria, :storage_dir, tmp)

    on_exit(fn ->
      File.rm_rf!(tmp)
      if old, do: Application.put_env(:alexandria, :storage_dir, old)
    end)

    {:ok, tmp: tmp}
  end

  test "put, exists?, get, and delete round-trip" do
    key = "documents/abc/v1/source.xml"
    data = "<document version=\"1.0\"/>"

    refute LocalAdapter.exists?(key)
    assert {:error, :not_found} = LocalAdapter.get(key)
    assert :ok = LocalAdapter.put(key, data)
    assert LocalAdapter.exists?(key)
    assert {:ok, ^data} = LocalAdapter.get(key)
    assert :ok = LocalAdapter.delete(key)
    refute LocalAdapter.exists?(key)
    assert :ok = LocalAdapter.delete(key)
  end

  test "rejects traversal and absolute keys" do
    for bad <- ["../escape", "/etc/passwd", "a/../../b", "a//b", "a\\b", "foo\0bar", ""] do
      assert {:error, :invalid_key} = LocalAdapter.put(bad, "x"), "expected reject for #{inspect(bad)}"
      assert {:error, :invalid_key} = LocalAdapter.get(bad)
      refute LocalAdapter.exists?(bad)
    end
  end
end
