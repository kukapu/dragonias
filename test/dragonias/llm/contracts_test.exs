defmodule Dragonias.LLM.ContractsTest do
  use ExUnit.Case, async: true

  import Dragonias.Test.SessionFixtures

  alias Dragonias.LLM.Contracts
  alias Dragonias.LLM.Contracts.ActionEnvelope

  test "valid DM turn envelopes are normalized into typed envelopes" do
    payload = valid_dm_payload()

    assert {:ok, %ActionEnvelope{} = envelope} = Contracts.validate_turn(:dm, payload)
    assert envelope.actor_id == "dm"
    assert envelope.intent == "narrate_scene"
    assert length(envelope.state_updates) == 1
    assert envelope.target_actor == "player-a"
  end

  test "valid player turn envelopes accept structured requests" do
    payload =
      valid_player_payload(%{"requests" => [%{"type" => "roll_d20", "reason" => "attack"}]})

    assert {:ok, %ActionEnvelope{} = envelope} = Contracts.validate_turn(:player, payload)
    assert envelope.actor_id == "player-a"
    assert [%{type: "roll_d20"}] = envelope.requests
    assert envelope.wants_to_act == false
  end

  test "valid roll requests accept composite dice expressions" do
    payload =
      valid_player_payload(%{
        "requests" => [
          %{
            "type" => "roll",
            "dice" => "2d6 1d4",
            "reason" => "daño del ataque",
            "dc" => 12,
            "modifier" => 1
          }
        ]
      })

    assert {:ok, %ActionEnvelope{} = envelope} = Contracts.validate_turn(:player, payload)

    assert [request] = envelope.requests
    assert request.type == "roll"
    assert request.dice == "2d6 1d4"
    assert request.dc == 12
    assert request.modifier == 1
  end

  test "roll requests require valid dice expressions" do
    payload =
      valid_player_payload(%{
        "requests" => [%{"type" => "roll", "dice" => "900d6", "reason" => "oops"}]
      })

    assert {:error, errors} = Contracts.validate_turn(:player, payload)
    assert "roll request dice must be a valid dice expression" in errors
  end

  test "roll requests require dice" do
    payload = valid_player_payload(%{"requests" => [%{"type" => "roll", "reason" => "attack"}]})

    assert {:error, errors} = Contracts.validate_turn(:player, payload)
    assert "roll request dice is required" in errors
  end

  test "DM roll requests require a player owner" do
    payload =
      valid_dm_payload(%{
        "target_actor" => nil,
        "requests" => [%{"type" => "roll", "dice" => "1d20", "reason" => "percepción"}]
      })

    assert {:error, errors} = Contracts.validate_turn(:dm, payload)
    assert "dm roll requests must include roller_actor_id or target_actor" in errors
  end

  test "DM roll requests can name the rolling player" do
    payload =
      valid_dm_payload(%{
        "target_actor" => nil,
        "requests" => [
          %{
            "type" => "roll",
            "roller_actor_id" => "player-a",
            "dice" => "1d20",
            "reason" => "percepción"
          }
        ]
      })

    assert {:ok, %ActionEnvelope{} = envelope} = Contracts.validate_turn(:dm, payload)
    assert [%{roller_actor_id: "player-a"}] = envelope.requests
  end

  test "unknown nested keys remain strings during normalization" do
    payload =
      valid_player_payload(%{
        "requests" => [%{"type" => "roll_d20", "reason" => "attack", "difficulty" => 12}]
      })

    assert {:ok, %ActionEnvelope{} = envelope} = Contracts.validate_turn(:player, payload)
    assert [%{"difficulty" => 12, type: "roll_d20"}] = envelope.requests
  end

  test "DM envelope with null target_actor is valid" do
    payload = valid_dm_payload(%{"target_actor" => nil})

    assert {:ok, %ActionEnvelope{} = envelope} = Contracts.validate_turn(:dm, payload)
    assert envelope.target_actor == nil
  end

  test "player envelope with wants_to_act true is valid" do
    payload = valid_player_payload(%{"wants_to_act" => true})

    assert {:ok, %ActionEnvelope{} = envelope} = Contracts.validate_turn(:player, payload)
    assert envelope.wants_to_act == true
  end

  test "any actor envelope can request next_actor" do
    payload = valid_player_payload(%{"next_actor" => "player-b"})

    assert {:ok, %ActionEnvelope{} = envelope} = Contracts.validate_turn(:player, payload)
    assert envelope.next_actor == "player-b"
  end

  test "envelope without dynamic turn fields is valid" do
    payload = %{
      "actor_id" => "dm",
      "intent" => "narrate",
      "spoken_text" => "test",
      "reasoning_summary" => "test",
      "state_updates" => [],
      "requests" => []
    }

    assert {:ok, %ActionEnvelope{} = envelope} = Contracts.validate_turn(:dm, payload)
    assert envelope.next_actor == nil
    assert envelope.target_actor == nil
    assert envelope.wants_to_act == nil
  end

  test "malformed payloads are rejected with field errors" do
    payload = %{
      "actor_id" => 7,
      "intent" => "attack",
      "spoken_text" => "oops",
      "reasoning_summary" => "oops",
      "state_updates" => %{},
      "requests" => []
    }

    assert {:error, errors} = Contracts.validate_turn(:player, payload)
    assert "actor_id must be a string" in errors
    assert "state_updates must be a list" in errors
  end

  test "non-map payloads are rejected before schema normalization" do
    assert {:error, ["payload must be a map"]} = Contracts.validate_turn(:dm, "freeform text")
  end

  test "invalid target_actor type is rejected" do
    payload = valid_dm_payload(%{"target_actor" => 123})

    assert {:error, errors} = Contracts.validate_turn(:dm, payload)
    assert "target_actor must be a string or null" in errors
  end

  test "invalid next_actor type is rejected" do
    payload = valid_player_payload(%{"next_actor" => 123})

    assert {:error, errors} = Contracts.validate_turn(:player, payload)
    assert "next_actor must be a string or null" in errors
  end

  test "invalid wants_to_act type is rejected" do
    payload = valid_player_payload(%{"wants_to_act" => "yes"})

    assert {:error, errors} = Contracts.validate_turn(:player, payload)
    assert "wants_to_act must be a boolean or null" in errors
  end

  test "valid initiative claims are normalized" do
    payload =
      valid_initiative_claim_payload("player-b", %{
        "wants_to_act" => true,
        "urgency" => 85,
        "intent" => "responder al matón",
        "reasoning_summary" => "Me ha insultado directamente."
      })

    assert {:ok, claim} = Contracts.validate_initiative_claim(payload)
    assert claim.actor_id == "player-b"
    assert claim.wants_to_act == true
    assert claim.urgency == 85
  end

  test "invalid initiative claim urgency is rejected" do
    payload = valid_initiative_claim_payload("player-b", %{"urgency" => 120})

    assert {:error, errors} = Contracts.validate_initiative_claim(payload)
    assert "urgency must be a number between 0 and 100" in errors
  end
end
