defmodule Alexandria.AITest do
  use ExUnit.Case, async: false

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

  test "validates supported popular providers and base URLs" do
    for id <- ~w(anthropic openai google openrouter fireworks_ai groq xai mistral deepseek ollama lmstudio vllm openai_compat) do
      assert AI.valid_provider?(id)
    end

    refute AI.valid_provider?("unknown-vendor")
    assert AI.valid_base_url?("https://api.openai.com/v1")
    assert AI.valid_base_url?("http://localhost:11434/v1")
    assert AI.valid_base_url?("http://127.0.0.1:8000/v1")
    refute AI.valid_base_url?("http://insecure.example.com/v1")
    refute AI.valid_base_url?("javascript:alert(1)")
  end

  test "builds ReqLLM inline model specs for native and custom OpenAI-compatible providers" do
    claude = AI.build_model(%{provider: "anthropic", model: "claude-sonnet-4-5", base_url: nil})
    assert claude.provider == :anthropic
    assert claude.id == "claude-sonnet-4-5"

    gemini = AI.build_model(%{provider: "google", model: "gemini-2.5-flash", base_url: nil})
    assert gemini.provider == :google
    assert gemini.id == "gemini-2.5-flash"

    fw = AI.build_model(%{provider: "fireworks_ai", model: "accounts/fireworks/models/llama-v3p3-70b-instruct", base_url: nil})
    assert fw.provider == :fireworks_ai

    custom = AI.build_model(%{provider: "openai_compat", model: "my-model", base_url: "http://localhost:8000/v1/chat/completions"})
    assert custom.provider == :openai
    assert custom.id == "my-model"
    assert custom.base_url == "http://localhost:8000/v1"
  end

  test "normalizes completions_url cleanly" do
    assert AI.completions_url("https://api.openai.com/v1") == "https://api.openai.com/v1/chat/completions"
    assert AI.completions_url("https://api.openai.com/v1/") == "https://api.openai.com/v1/chat/completions"
    assert AI.completions_url("https://api.openai.com/v1/chat/completions") == "https://api.openai.com/v1/chat/completions"
  end
end
