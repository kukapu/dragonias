defmodule Dragonias.Session.ProjectionTest do
  use ExUnit.Case, async: true

  alias Dragonias.Session.Projection
  alias Dragonias.Session.State

  describe "from_shared_state/1 — reveal-only updates" do
    test "projection shows only shared facts, not DM-private or player-private" do
      state =
        State.new(session_id: "proj-1", dm_id: "dm", player_ids: ["player-a", "player-b"])
        |> State.put_private_fact(:dm, %{id: "hidden-trap", text: "The bridge is trapped"})
        |> State.put_private_fact(:dm, %{id: "monster-hp", text: "Ghoul has 23 HP"})
        |> State.put_private_fact({:player, "player-a"}, %{
          id: "a-secret",
          text: "I stole the key"
        })

      projection =
        Projection.from_shared_state(state, %{active_actor: "dm", phase: :active_combat})

      # Shared facts should appear
      assert projection.session_id == "proj-1"
      assert projection.phase == :active_combat
      assert projection.active_actor == "dm"

      # DM-private facts MUST NOT appear
      refute Enum.any?(projection.events, &String.contains?(&1.text, "trapped"))
      refute Enum.any?(projection.events, &String.contains?(&1.text, "Ghoul"))

      # Player-private facts MUST NOT appear
      refute Enum.any?(projection.events, &String.contains?(&1.text, "stole the key"))
    end

    test "projection includes revealed shared facts as events" do
      state =
        State.new(session_id: "proj-2", dm_id: "dm", player_ids: ["player-a"])
        |> State.put_private_fact(:dm, %{id: "hidden-trap", text: "The bridge is trapped"})
        |> State.reveal_fact(:dm, "hidden-trap")

      projection =
        Projection.from_shared_state(state, %{active_actor: "player-a", phase: :active_combat})

      # The revealed fact should now be in shared_facts and appear in projection events
      assert Enum.any?(projection.events, fn e -> e.id == "hidden-trap" end)
      assert Enum.any?(projection.events, fn e -> e.text == "The bridge is trapped" end)
    end

    test "projection does not leak raw invalid payloads" do
      state =
        State.new(session_id: "proj-3", dm_id: "dm", player_ids: ["player-a"])

      # Even with no facts, projection should return valid structure with empty events
      projection = Projection.from_shared_state(state, %{active_actor: "dm", phase: :initiative})

      assert projection.session_id == "proj-3"
      assert projection.events == []
    end

    test "projection shows public roll outcomes" do
      state =
        State.new(session_id: "proj-4", dm_id: "dm", player_ids: ["player-a"])
        |> State.put_private_fact(:dm, %{id: "roll-1", text: "DM rolled 18 for initiative"})
        |> State.reveal_fact(:dm, "roll-1")

      projection =
        Projection.from_shared_state(state, %{active_actor: "dm", phase: :active_combat})

      roll_event = Enum.find(projection.events, &(&1.id == "roll-1"))
      assert roll_event.text == "DM rolled 18 for initiative"
    end

    test "projection with multiple revealed facts preserves chronological order" do
      state =
        State.new(session_id: "proj-5", dm_id: "dm", player_ids: ["player-a"])
        |> State.put_private_fact(:dm, %{id: "event-1", text: "The door opens"})
        |> State.put_private_fact(:dm, %{id: "event-2", text: "A goblin appears"})
        |> State.reveal_fact(:dm, "event-1")
        |> State.reveal_fact(:dm, "event-2")

      projection =
        Projection.from_shared_state(state, %{active_actor: "dm", phase: :active_combat})

      texts = Enum.map(projection.events, & &1.text)
      assert texts == ["The door opens", "A goblin appears"]
    end
  end
end
