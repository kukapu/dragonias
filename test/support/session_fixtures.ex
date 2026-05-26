defmodule Dragonias.Test.SessionFixtures do
  @moduledoc """
  Shared test fixtures for session-related tests.
  """

  alias Dragonias.LLM.Contracts.ActionEnvelope
  alias Dragonias.Session.Director

  @default_session_id "test-session-1"
  @default_dm_id "dm"
  @default_player_ids ["player-a", "player-b"]
  @default_seed "test-seed"

  def start_director(overrides \\ []) do
    opts = [
      session_id: Keyword.get(overrides, :session_id, @default_session_id),
      dm_id: Keyword.get(overrides, :dm_id, @default_dm_id),
      player_ids: Keyword.get(overrides, :player_ids, @default_player_ids),
      seed: Keyword.get(overrides, :seed, @default_seed),
      llm_client: Keyword.get(overrides, :llm_client, Dragonias.LLM.ClientMock),
      personality: Keyword.get(overrides, :personality),
      scenario: Keyword.get(overrides, :scenario),
      player_config: Keyword.get(overrides, :player_config, %{})
    ]

    Director.start_link(opts)
  end

  def build_envelope(actor_id, intent, requests \\ []) do
    %ActionEnvelope{
      actor_id: actor_id,
      intent: intent,
      spoken_text: "I #{intent}",
      reasoning_summary: "reasoning for #{intent}",
      state_updates: [],
      requests: requests
    }
  end

  def valid_dm_payload(overrides \\ %{}) do
    %{
      "actor_id" => "dm",
      "intent" => "narrate_scene",
      "spoken_text" => "The torches flicker as the crypt wakes.",
      "reasoning_summary" => "Introduce the room and invite action.",
      "state_updates" => [
        %{
          "scope" => "shared",
          "op" => "append_fact",
          "key" => "scene",
          "value" => "Ancient crypt"
        }
      ],
      "requests" => [],
      "target_actor" => "player-a"
    }
    |> Map.merge(overrides)
  end

  def valid_player_payload(overrides \\ %{}) do
    %{
      "actor_id" => "player-a",
      "intent" => "explore",
      "spoken_text" => "I examine the ancient door.",
      "reasoning_summary" => "Being cautious before entering.",
      "state_updates" => [],
      "requests" => [],
      "wants_to_act" => false
    }
    |> Map.merge(overrides)
  end

  def valid_initiative_claim_payload(actor_id \\ "player-a", overrides \\ %{}) do
    %{
      "actor_id" => actor_id,
      "wants_to_act" => false,
      "urgency" => 0,
      "intent" => "esperar",
      "reasoning_summary" => "No es mi momento.",
      "next_actor" => nil
    }
    |> Map.merge(overrides)
  end

  def json_encode!(map) do
    Jason.encode!(map)
  end

  def pubsub_server do
    Dragonias.pubsub_server()
  end

  def ok_dm_response(overrides \\ %{}) do
    {:ok,
     %{
       "choices" => [
         %{
           "message" => %{
             "content" => json_encode!(valid_dm_payload(overrides))
           }
         }
       ]
     }}
  end

  def ok_player_response(actor_id \\ "player-a", overrides \\ %{}) do
    {:ok,
     %{
       "choices" => [
         %{
           "message" => %{
             "content" =>
               json_encode!(valid_player_payload(Map.merge(%{"actor_id" => actor_id}, overrides)))
           }
         }
       ]
     }}
  end

  def ok_initiative_claim_response(actor_id \\ "player-a", overrides \\ %{}) do
    {:ok,
     %{
       "choices" => [
         %{
           "message" => %{
             "content" => json_encode!(valid_initiative_claim_payload(actor_id, overrides))
           }
         }
       ]
     }}
  end
end
