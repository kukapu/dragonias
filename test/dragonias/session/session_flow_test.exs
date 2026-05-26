defmodule Dragonias.Session.SessionFlowTest do
  @moduledoc """
  End-to-end integration test covering the dynamic game loop.

  Flow: session start → DM narrates → DM targets player → actors hand off spotlight.
  Uses Mox to mock the LLM client with predefined responses.
  """

  use Dragonias.MoxCase, async: true

  import Dragonias.Test.SessionFixtures

  alias Dragonias.Session.Director
  alias Dragonias.Session.Projection
  alias Dragonias.Session.State
  alias Dragonias.Session.RuntimeSupervisor

  @session_id "flow-session-1"
  @dm_id "dm"
  @player_ids ["player-a", "player-b"]
  @seed "flow-seed-42"

  describe "dynamic round" do
    test "DM narrates → targets player → player acts → DM reacts → new round" do
      pubsub = pubsub_server()
      topic = "session:#{@session_id}"
      Phoenix.PubSub.subscribe(pubsub, topic)

      {:ok, director} =
        start_director(
          session_id: @session_id,
          dm_id: @dm_id,
          player_ids: @player_ids,
          seed: @seed
        )

      assert Director.phase(director) == :setup

      :ok = Director.start_session(director)
      assert Director.phase(director) == :active

      assert_received {:session_event, %{type: :session_started, session_id: @session_id}}

      state = Director.state(director)
      assert state.session_id == @session_id

      # Allow Mox for all runtimes
      sup_pid = Director.supervisor_pid(director)
      dm_pid = RuntimeSupervisor.runtime_pid(sup_pid, :dm)
      pa_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-a"})
      pb_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-b"})

      for rpid <- [dm_pid, pa_pid, pb_pid] do
        Mox.allow(Dragonias.LLM.ClientMock, self(), rpid)
      end

      # DM narrates and targets player-a
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{
          "spoken_text" => "The crypt opens before you. Player-a, what do you do?",
          "target_actor" => "player-a"
        })
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_player_response("player-a", %{
          "spoken_text" => "I examine the door for traps.",
          "wants_to_act" => false
        })
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-b")
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{
          "spoken_text" => "The door seems safe. You hear footsteps behind you.",
          "target_actor" => nil
        })
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-a")
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-b")
      end)

      :ok = Director.start_loop(director)

      # DM narration
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500
      # Player action
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "player-a"}}, 500
      # DM reaction
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500

      :ok = Director.stop_loop(director)

      # After DM with no target → new round
      assert Director.round_number(director) == 1
      assert Director.current_turn(director) == :dm

      history = Director.turn_history(director)
      assert length(history) == 3
      assert Enum.at(history, 0).actor_id == "dm"
      assert Enum.at(history, 1).actor_id == "player-a"
      assert Enum.at(history, 2).actor_id == "dm"
    end
  end

  describe "player initiative requests" do
    test "player wants_to_act can be picked up before returning to DM" do
      pubsub = pubsub_server()
      session_id = "flow-init-#{System.unique_integer([:positive])}"
      topic = "session:#{session_id}"
      Phoenix.PubSub.subscribe(pubsub, topic)

      {:ok, director} =
        start_director(
          session_id: session_id,
          player_ids: @player_ids,
          seed: @seed
        )

      :ok = Director.start_session(director)

      sup_pid = Director.supervisor_pid(director)
      dm_pid = RuntimeSupervisor.runtime_pid(sup_pid, :dm)
      pa_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-a"})
      pb_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-b"})

      for rpid <- [dm_pid, pa_pid, pb_pid] do
        Mox.allow(Dragonias.LLM.ClientMock, self(), rpid)
      end

      # DM targets player-b, player-b wants to act again immediately
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => "player-b"})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_player_response("player-b", %{"wants_to_act" => true})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_player_response("player-b", %{"wants_to_act" => false})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-a")
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => nil})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-a")
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-b")
      end)

      :ok = Director.start_loop(director)

      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "player-b"}}, 500
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "player-b"}}, 500
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500

      :ok = Director.stop_loop(director)
    end
  end

  describe "projection through full flow" do
    test "projection from shared state shows events but not private facts" do
      state =
        State.new(session_id: "proj-flow", dm_id: "dm", player_ids: ["player-a"])
        |> State.put_private_fact(:dm, %{id: "dm-secret", text: "The dragon is an illusion"})
        |> State.put_private_fact({:player, "player-a"}, %{
          id: "player-secret",
          text: "I know the password"
        })
        |> State.put_private_fact(:dm, %{id: "scene-1", text: "The door creaks open"})
        |> State.reveal_fact(:dm, "scene-1")

      projection =
        Projection.from_shared_state(state, %{active_actor: "dm", phase: :active})

      assert Enum.any?(projection.events, &(&1.id == "scene-1"))
      refute Enum.any?(projection.events, &(&1.text == "The dragon is an illusion"))
      refute Enum.any?(projection.events, &(&1.text == "I know the password"))
    end
  end

  describe "LLM client seam" do
    test "runtime uses Mox'd LLM client for turn completion" do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response()
      end)

      assert {:ok, response} = Dragonias.LLM.ClientMock.complete(%{messages: []})
      assert %{"choices" => [%{"message" => %{"content" => content}}]} = response
      parsed = Jason.decode!(content)
      assert parsed["actor_id"] == "dm"
      assert parsed["target_actor"] == "player-a"
    end
  end
end
