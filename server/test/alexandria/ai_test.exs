defmodule Alexandria.AITest do
  use ExUnit.Case, async: false

  alias Alexandria.Accounts.User
  alias Alexandria.AI

  test "encrypts and decrypts API keys round-trip via Plug.Crypto" do
    secret = "sk-test-1234567890abcdef"
    enc = AI.encrypt_api_key(secret)
    assert is_binary(enc)
    refute enc =~ secret
    assert {:ok, ^secret} = AI.decrypt_api_key(enc)
    assert {:error, _} = AI.decrypt_api_key("tampered-value")
    assert {:error, :empty} = AI.decrypt_api_key(nil)
  end

  test "validates base URLs safely (https + loopback only)" do
    assert AI.valid_base_url?("https://api.openai.com/v1")
    assert AI.valid_base_url?("https://openrouter.ai/api/v1")
    assert AI.valid_base_url?("http://localhost:11434/v1")
    assert AI.valid_base_url?("http://127.0.0.1:8000/v1")
    refute AI.valid_base_url?("http://insecure.example.com/v1")
    refute AI.valid_base_url?("javascript:alert(1)")
    refute AI.valid_base_url?("file:///etc/passwd")
  end

  test "normalizes completions_url cleanly" do
    assert AI.completions_url("https://api.openai.com/v1") == "https://api.openai.com/v1/chat/completions"
    assert AI.completions_url("https://api.openai.com/v1/") == "https://api.openai.com/v1/chat/completions"
    assert AI.completions_url("https://api.openai.com/v1/chat/completions") == "https://api.openai.com/v1/chat/completions"
  end

  test "prefers user BYOK config over instance env defaults" do
    System.put_env("AI_BASE_URL", "https://env.example.com/v1")
    System.put_env("AI_MODEL", "env-model")
    System.put_env("AI_API_KEY", "env-key")

    on_exit(fn ->
      System.delete_env("AI_BASE_URL")
      System.delete_env("AI_MODEL")
      System.delete_env("AI_API_KEY")
    end)

    assert {:ok, %{source: :env, model: "env-model", api_key: "env-key"}} = AI.resolve_config(nil)

    user = %User{
      ai_base_url: "http://localhost:11434/v1",
      ai_model: "qwen2.5:7b",
      ai_api_key_encrypted: AI.encrypt_api_key("user-key")
    }

    assert {:ok, %{source: :user, base_url: "http://localhost:11434/v1", model: "qwen2.5:7b", api_key: "user-key"}} =
             AI.resolve_config(user)
  end
end
