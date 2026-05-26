defmodule Dragonias.LLM.OpenRouterClientTest do
  use Dragonias.MoxCase, async: true

  import Dragonias.Test.SessionFixtures

  alias Dragonias.LLM.OpenRouterClient

  describe "complete/1 — request mapping" do
    test "sends a well-formed Req request to the OpenRouter chat completions endpoint" do
      prompt = %{
        model: "openai/gpt-4o",
        messages: [
          %{role: "system", content: "You are a D&D Dungeon Master."},
          %{role: "user", content: "Describe the scene."}
        ]
      }

      req = OpenRouterClient.build_request(prompt)

      assert to_string(req.url) == "https://openrouter.ai/api/v1/chat/completions"
      assert req.method == :post

      decoded_body = Jason.decode!(req.body)
      assert decoded_body["model"] == "openai/gpt-4o"
      assert length(decoded_body["messages"]) == 2

      assert Req.Request.get_header(req, "content-type") == ["application/json"]
    end

    test "includes authorization header from application config" do
      req =
        OpenRouterClient.build_request(%{
          model: "test",
          messages: [],
          api_key: "test-key-123"
        })

      assert Req.Request.get_header(req, "authorization") == ["Bearer test-key-123"]
    end
  end

  describe "complete/1 — successful response" do
    test "extracts the first choice message content from a valid OpenRouter response" do
      # Verify parse_response handles a well-shaped OpenRouter response map
      dm_payload = valid_dm_payload(%{"state_updates" => [], "requests" => []})
      content_json = json_encode!(dm_payload)

      response = %{
        "choices" => [
          %{"message" => %{"content" => content_json}}
        ]
      }

      assert {:ok, parsed} = OpenRouterClient.parse_response(response)
      assert parsed["actor_id"] == "dm"
      assert parsed["intent"] == "narrate_scene"
    end

    test "returns the raw content string when content is not valid JSON" do
      response = %{
        "choices" => [
          %{"message" => %{"content" => "Just plain text, not JSON"}}
        ]
      }

      assert {:ok, parsed} = OpenRouterClient.parse_response(response)
      assert parsed == "Just plain text, not JSON"
    end
  end

  describe "complete/1 — transport errors" do
    test "wraps Req errors in a tagged tuple" do
      # parse_error handles Req-style error maps
      error = %{reason: :timeout}

      assert {:error, %{reason: :timeout}} = OpenRouterClient.parse_error(error)
    end

    test "wraps connection refused errors" do
      error = %{reason: :connection_refused}

      assert {:error, %{reason: :connection_refused}} = OpenRouterClient.parse_error(error)
    end
  end
end
