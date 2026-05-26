defmodule Dragonias.Session.StateTest do
  use ExUnit.Case, async: true

  alias Dragonias.Session.State

  test "player packets exclude DM notes and other players private facts" do
    state =
      State.new(session_id: "session-1", dm_id: "dm", player_ids: ["player-a", "player-b"])
      |> State.put_private_fact(:dm, %{id: "dm-note", text: "The bridge is trapped"})
      |> State.put_private_fact({:player, "player-a"}, %{id: "a-secret", text: "I stole the map"})
      |> State.put_private_fact({:player, "player-b"}, %{
        id: "b-secret",
        text: "I distrust the wizard"
      })

    packet = State.packet_for(state, {:player, "player-b"})

    refute Enum.any?(packet.dm_private_facts, &(&1.id == "dm-note"))
    refute Enum.any?(packet.private_facts, &(&1.id == "a-secret"))
    assert Enum.any?(packet.private_facts, &(&1.id == "b-secret"))
  end

  test "DM packets include DM-private facts" do
    state =
      State.new(session_id: "session-1", dm_id: "dm", player_ids: ["player-a"])
      |> State.put_private_fact(:dm, %{id: "dm-note", text: "The mimic waits behind the throne"})

    packet = State.packet_for(state, :dm)

    assert Enum.any?(packet.dm_private_facts, &(&1.id == "dm-note"))
  end

  test "revealed player facts move into shared state" do
    state =
      State.new(session_id: "session-1", dm_id: "dm", player_ids: ["player-a", "player-b"])
      |> State.put_private_fact({:player, "player-a"}, %{
        id: "a-secret",
        text: "The sigil opens the gate"
      })
      |> State.reveal_fact({:player, "player-a"}, "a-secret")

    spectator_packet = State.packet_for(state, :spectator)
    player_a_packet = State.packet_for(state, {:player, "player-a"})

    assert Enum.any?(spectator_packet.shared_facts, &(&1.id == "a-secret"))
    refute Enum.any?(player_a_packet.private_facts, &(&1.id == "a-secret"))
  end

  describe "apply_updates/2" do
    test "append_fact to shared scope adds fact to shared_facts" do
      state = State.new(session_id: "s1", dm_id: "dm", player_ids: ["p1"])

      updates = [
        %{op: "append_fact", scope: "shared", key: "scene", value: "Dark forest"}
      ]

      result = State.apply_updates(state, updates)

      assert length(result.shared_facts) == 1
      [fact] = result.shared_facts
      assert fact.key == "scene"
      assert fact.value == "Dark forest"
    end

    test "append_fact to dm scope adds fact to dm_private_facts" do
      state = State.new(session_id: "s1", dm_id: "dm", player_ids: ["p1"])

      updates = [
        %{op: "append_fact", scope: "dm", key: "monster_hp", value: "42"}
      ]

      result = State.apply_updates(state, updates)

      assert length(result.dm_private_facts) == 1
      [fact] = result.dm_private_facts
      assert fact.key == "monster_hp"
      assert fact.value == "42"
    end

    test "append_fact to player scope adds fact to that player's private facts" do
      state = State.new(session_id: "s1", dm_id: "dm", player_ids: ["player-a", "player-b"])

      updates = [
        %{
          op: "append_fact",
          scope: "player",
          player_id: "player-a",
          key: "goal",
          value: "Find the amulet"
        }
      ]

      result = State.apply_updates(state, updates)

      player_a_facts = Map.get(result.player_private_facts, "player-a")
      assert length(player_a_facts) == 1
      [fact] = player_a_facts
      assert fact.key == "goal"
      assert fact.value == "Find the amulet"

      # player-b should be unaffected
      assert Map.get(result.player_private_facts, "player-b") == []
    end

    test "unknown op is silently skipped" do
      state = State.new(session_id: "s1", dm_id: "dm", player_ids: ["p1"])

      updates = [
        %{op: "delete_everything", scope: "shared", key: "x", value: "y"}
      ]

      result = State.apply_updates(state, updates)

      assert result.shared_facts == []
      assert result.dm_private_facts == []
    end

    test "unknown scope is silently skipped" do
      state = State.new(session_id: "s1", dm_id: "dm", player_ids: ["p1"])

      updates = [
        %{op: "append_fact", scope: "nonexistent_scope", key: "x", value: "y"}
      ]

      result = State.apply_updates(state, updates)

      assert result.shared_facts == []
      assert result.dm_private_facts == []
    end

    test "empty updates list returns unchanged state" do
      state = State.new(session_id: "s1", dm_id: "dm", player_ids: ["p1"])

      result = State.apply_updates(state, [])

      assert result == state
    end

    test "multiple updates apply in order" do
      state = State.new(session_id: "s1", dm_id: "dm", player_ids: ["p1"])

      updates = [
        %{op: "append_fact", scope: "shared", key: "scene", value: "Forest"},
        %{op: "append_fact", scope: "shared", key: "weather", value: "Raining"},
        %{op: "append_fact", scope: "dm", key: "trap", value: "Pit trap ahead"}
      ]

      result = State.apply_updates(state, updates)

      assert length(result.shared_facts) == 2
      assert length(result.dm_private_facts) == 1

      shared_keys = Enum.map(result.shared_facts, & &1.key)
      assert "scene" in shared_keys
      assert "weather" in shared_keys
    end

    test "append_fact with atom ops and scopes works" do
      state = State.new(session_id: "s1", dm_id: "dm", player_ids: ["p1"])

      updates = [
        %{op: :append_fact, scope: :shared, key: "location", value: "Dungeon"}
      ]

      result = State.apply_updates(state, updates)

      assert length(result.shared_facts) == 1
      [fact] = result.shared_facts
      assert fact.key == "location"
      assert fact.value == "Dungeon"
    end

    test "player append_fact with unknown player_id is silently skipped" do
      state = State.new(session_id: "s1", dm_id: "dm", player_ids: ["p1"])

      updates = [
        %{op: "append_fact", scope: "player", player_id: "unknown-player", key: "x", value: "y"}
      ]

      result = State.apply_updates(state, updates)

      # No crash, state unchanged for players
      assert Map.get(result.player_private_facts, "p1") == []
    end
  end
end
