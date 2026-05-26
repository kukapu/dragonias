defmodule Dragonias.LLM.ValidatorTest do
  use Dragonias.MoxCase, async: true

  import Dragonias.Test.SessionFixtures

  alias Dragonias.LLM.Validator

  describe "validate_and_repair/3 — valid envelope on first attempt" do
    test "returns ok tuple with parsed envelope when LLM returns valid JSON" do
      raw_json = json_encode!(valid_dm_payload(%{"requests" => [], "state_updates" => []}))

      assert {:ok, envelope} = Validator.validate_and_repair(:dm, raw_json)
      assert envelope.actor_id == "dm"
      assert envelope.intent == "narrate_scene"
    end

    test "accepts valid JSON wrapped in markdown fences" do
      raw_json = json_encode!(valid_dm_payload(%{"requests" => [], "state_updates" => []}))
      fenced_json = "```json\n#{raw_json}\n```"

      assert {:ok, envelope} = Validator.validate_and_repair(:dm, fenced_json)
      assert envelope.actor_id == "dm"
    end
  end

  describe "validate_and_repair/3 — repair loop" do
    test "sends repair prompt and succeeds on second attempt" do
      invalid_json = ~s({"actor_id": "dm", "intent": "frame_scene"})
      # Missing required fields: spoken_text, reasoning_summary, state_updates, requests

      repaired_json =
        json_encode!(%{
          "actor_id" => "dm",
          "intent" => "frame_scene",
          "spoken_text" => "The torches flicker.",
          "reasoning_summary" => "Setting the scene.",
          "state_updates" => [],
          "requests" => []
        })

      # First call returns invalid, second call returns valid
      Dragonias.LLM.ClientMock
      |> expect(:complete, fn _prompt ->
        {:ok, %{"choices" => [%{"message" => %{"content" => repaired_json}}]}}
      end)

      assert {:ok, envelope} =
               Validator.validate_and_repair(:dm, invalid_json,
                 llm_client: Dragonias.LLM.ClientMock
               )

      assert envelope.spoken_text == "The torches flicker."
    end

    test "accepts repaired JSON wrapped in markdown fences" do
      invalid_json = ~s({"actor_id": "dm", "intent": "frame_scene"})

      repaired_json =
        %{
          "actor_id" => "dm",
          "intent" => "frame_scene",
          "spoken_text" => "The torches flicker.",
          "reasoning_summary" => "Setting the scene.",
          "state_updates" => [],
          "requests" => []
        }
        |> json_encode!()

      Dragonias.LLM.ClientMock
      |> expect(:complete, fn _prompt ->
        {:ok, %{"choices" => [%{"message" => %{"content" => "```json\n#{repaired_json}\n```"}}]}}
      end)

      assert {:ok, envelope} =
               Validator.validate_and_repair(:dm, invalid_json,
                 llm_client: Dragonias.LLM.ClientMock
               )

      assert envelope.spoken_text == "The torches flicker."
    end

    test "exhausts retry budget and returns structured failure" do
      invalid_json = "this is not JSON at all"

      # Both retries also return invalid JSON
      Dragonias.LLM.ClientMock
      |> expect(:complete, 2, fn _prompt ->
        {:ok, %{"choices" => [%{"message" => %{"content" => "still invalid"}}]}}
      end)

      assert {:error, %{reason: :repair_exhausted, attempts: 2}} =
               Validator.validate_and_repair(:dm, invalid_json,
                 llm_client: Dragonias.LLM.ClientMock,
                 max_retries: 2
               )
    end
  end

  describe "validate_and_repair/3 — JSON parse failures" do
    test "returns error when raw content is not valid JSON and no client provided" do
      assert {:error, %{reason: :invalid_json}} =
               Validator.validate_and_repair(:dm, "not valid json []]")
    end

    test "returns error when JSON is valid but missing required fields with no repair client" do
      incomplete = Jason.encode!(%{"actor_id" => "dm"})

      assert {:error, %{reason: :schema_invalid}} =
               Validator.validate_and_repair(:dm, incomplete)
    end
  end

  describe "build_repair_prompt/2" do
    test "includes the original content and validation errors" do
      errors = ["spoken_text is required", "reasoning_summary is required"]
      raw = ~s({"actor_id": "dm"})

      prompt = Validator.build_repair_prompt(raw, errors)

      assert prompt =~ "spoken_text is required"
      assert prompt =~ "reasoning_summary is required"
      assert prompt =~ "actor_id"
    end
  end
end
