defmodule Dragonias.Session.DirectorTest do
  use Dragonias.MoxCase, async: true

  import Dragonias.Test.SessionFixtures

  alias Dragonias.Session.Director
  alias Dragonias.Session.RuntimeSupervisor

  @session_id "session-director-1"
  @dm_id "dm"
  @player_ids ["player-a", "player-b"]
  @seed "test-seed-1"

  describe "session lifecycle" do
    test "Director starts in :setup phase" do
      {:ok, pid} = start_director(session_id: @session_id, seed: @seed)
      assert Director.phase(pid) == :setup
    end

    test "start_session transitions from :setup to :active and creates runtimes" do
      {:ok, pid} =
        start_director(
          session_id: @session_id,
          dm_id: @dm_id,
          player_ids: @player_ids,
          seed: @seed
        )

      assert :ok = Director.start_session(pid)
      assert Director.phase(pid) == :active

      state = Director.state(pid)
      assert state.session_id == @session_id
      assert state.dm_id == @dm_id
      assert state.player_ids == @player_ids
    end

    test "start_session publishes session_started event" do
      Phoenix.PubSub.subscribe(pubsub_server(), "session:#{@session_id}")

      {:ok, pid} =
        start_director(
          session_id: @session_id,
          seed: @seed,
          scenario: "Dungeon Crawl",
          player_ids: ["player-a"],
          player_config: %{
            "player-a" => %{character_name: "Mira Ashvale", personality: "Wizard"}
          }
        )

      :ok = Director.start_session(pid)

      assert_received {:session_event,
                       %{
                         type: :session_started,
                         session_id: @session_id,
                         actor_name: "Prólogo",
                         actor_role: "Contexto",
                         text: text,
                         players: [%{name: "Mira Ashvale", role: "Wizard"}]
                       }}

      assert text =~ "Prólogo"
      assert text =~ "ruina subterránea"
      assert text =~ "Mira Ashvale (Wizard)"
      assert length(String.split(text, "\n", trim: true)) == 6
      refute text =~ "cuando controles"
      refute text =~ "podrás responder"
      refute text =~ "DM abrirá"
    end

    test "start_session is idempotent — second call returns error" do
      {:ok, pid} = start_director(session_id: @session_id, seed: @seed)
      :ok = Director.start_session(pid)

      assert {:error, %{reason: :invalid_phase}} = Director.start_session(pid)
      assert Director.phase(pid) == :active
    end
  end

  describe "turn state" do
    setup do
      {:ok, pid} = start_director(session_id: @session_id, seed: @seed)
      :ok = Director.start_session(pid)

      sup_pid = Director.supervisor_pid(pid)
      dm_pid = RuntimeSupervisor.runtime_pid(sup_pid, :dm)
      pa_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-a"})
      pb_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-b"})

      for rpid <- [dm_pid, pa_pid, pb_pid] do
        Mox.allow(Dragonias.LLM.ClientMock, self(), rpid)
      end

      Dragonias.LLM.ClientMock
      |> Mox.stub(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => nil, "next_actor" => "dm"})
      end)

      %{pid: pid}
    end

    test "initial turn is :dm", %{pid: pid} do
      assert Director.current_turn(pid) == :dm
    end

    test "turn_history starts empty", %{pid: pid} do
      assert Director.turn_history(pid) == []
    end

    test "round_number starts at 0", %{pid: pid} do
      assert Director.round_number(pid) == 0
    end

    test "pending_requests starts empty", %{pid: pid} do
      assert Director.pending_requests(pid) == []
    end

    test "supervisor_pid returns a live process", %{pid: pid} do
      sup_pid = Director.supervisor_pid(pid)
      assert is_pid(sup_pid)
      assert Process.alive?(sup_pid)
    end
  end

  describe "loop control" do
    setup do
      {:ok, pid} = start_director(session_id: @session_id, seed: @seed)
      :ok = Director.start_session(pid)
      %{pid: pid}
    end

    test "start_loop returns :ok in :active phase", %{pid: pid} do
      assert :ok = Director.start_loop(pid)
      assert Director.loop_active?(pid) == true
      :ok = Director.stop_loop(pid)
    end

    test "start_loop returns error in :setup phase" do
      {:ok, pid} = start_director(session_id: "loop-no-phase", seed: @seed)
      assert {:error, %{reason: :invalid_phase}} = Director.start_loop(pid)
    end

    test "start_loop returns error when already active", %{pid: pid} do
      :ok = Director.start_loop(pid)
      assert {:error, %{reason: :loop_already_active}} = Director.start_loop(pid)
      :ok = Director.stop_loop(pid)
    end

    test "stop_loop sets loop_active to false", %{pid: pid} do
      :ok = Director.start_loop(pid)
      assert :ok = Director.stop_loop(pid)
      assert Director.loop_active?(pid) == false
    end

    test "pause_loop sets loop_active to false", %{pid: pid} do
      :ok = Director.start_loop(pid)
      assert :ok = Director.pause_loop(pid)
      assert Director.loop_active?(pid) == false
    end
  end

  describe "dynamic game loop" do
    setup do
      session_id = "loop-dm-#{System.unique_integer([:positive])}"

      {:ok, pid} =
        start_director(
          session_id: session_id,
          dm_id: @dm_id,
          player_ids: @player_ids,
          seed: @seed
        )

      :ok = Director.start_session(pid)

      Phoenix.PubSub.subscribe(pubsub_server(), "session:#{session_id}")

      sup_pid = Director.supervisor_pid(pid)

      dm_pid = RuntimeSupervisor.runtime_pid(sup_pid, :dm)
      pa_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-a"})
      pb_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-b"})

      for rpid <- [dm_pid, pa_pid, pb_pid] do
        Mox.allow(Dragonias.LLM.ClientMock, self(), rpid)
      end

      %{pid: pid, session_id: session_id, dm_pid: dm_pid, pa_pid: pa_pid, pb_pid: pb_pid}
    end

    test "DM turn with target_actor triggers player turn then back to DM", %{pid: pid} do
      # DM turn → targets player-a → player-a turn → back to DM
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => "player-a"})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_player_response("player-a")
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-b")
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => nil, "next_actor" => "dm"})
      end)

      :ok = Director.start_loop(pid)

      # DM turn
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500
      # Player-a turn
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "player-a"}}, 500
      # DM again
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500

      :ok = Director.stop_loop(pid)
    end

    test "DM turn without target_actor starts new round", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => nil})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-a")
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-b")
      end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500

      assert Director.round_number(pid) == 1
      assert Director.current_turn(pid) == :dm

      :ok = Director.stop_loop(pid)
    end

    test "DM turn without target_actor polls players for initiative", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => nil})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-a")
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-b", %{
          "wants_to_act" => true,
          "urgency" => 85,
          "intent" => "responder al matón"
        })
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_player_response("player-b")
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-a")
      end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "player-b"}}, 500

      :ok = Director.stop_loop(pid)
    end

    test "turn_history accumulates across DM and player turns", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => "player-b"})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_player_response("player-b")
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-a")
      end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "player-b"}}, 500

      :ok = Director.stop_loop(pid)

      history = Director.turn_history(pid)
      assert length(history) == 2
      assert hd(history).actor_id == "dm"
      assert List.last(history).actor_id == "player-b"
    end

    test "state_updates from envelope are applied", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{
          "state_updates" => [
            %{
              "op" => "append_fact",
              "scope" => "shared",
              "key" => "scene",
              "value" => "Dark forest"
            }
          ]
        })
      end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed}}, 500

      :ok = Director.stop_loop(pid)

      state = Director.state(pid)
      assert length(state.shared_facts) == 2
      assert Enum.any?(state.shared_facts, &match?(%{key: "scene", value: "Dark forest"}, &1))

      intro_id = "session-#{state.session_id}-intro"

      assert Enum.any?(state.shared_facts, fn
               %{id: ^intro_id, text: text} -> is_binary(text)
               _fact -> false
             end)
    end

    test "dice requests are rolled and routed to DM for resolution", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => "player-a"})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_player_response("player-a", %{
          "spoken_text" => "Lanzo mi hacha contra el espectro.",
          "requests" => [
            %{
              "type" => "roll",
              "dice" => "2d6 1d4",
              "reason" => "daño del ataque",
              "dc" => 8
            }
          ],
          "next_actor" => nil
        })
      end)
      |> Mox.expect(:complete, fn prompt ->
        prompt_text = Enum.map_join(prompt.messages, "\n", & &1.content)

        assert prompt_text =~ "Recent Dice Results"
        assert prompt_text =~ "2d6+1d4"
        assert prompt_text =~ "daño del ataque"

        ok_dm_response(%{"target_actor" => nil, "next_actor" => "dm"})
      end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "player-a"}}, 500

      assert_receive {:session_event,
                      %{
                        type: :dice_rolled,
                        actor_id: "player-a",
                        dice: "2d6+1d4",
                        total: total,
                        outcome: outcome
                      }},
                     500

      assert total in 3..16
      assert outcome in [:success, :failure]

      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500

      :ok = Director.stop_loop(pid)
    end

    test "DM dice requests are rolled for the named player", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => "player-b"})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_player_response("player-b", %{
          "spoken_text" => "Me muevo por el callejón sin hacer ruido.",
          "next_actor" => "dm"
        })
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{
          "target_actor" => nil,
          "requests" => [
            %{
              "type" => "roll",
              "roller_actor_id" => "player-b",
              "dice" => "1d20",
              "reason" => "tirada de Sigilo",
              "dc" => 14
            }
          ]
        })
      end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "player-b"}}, 500

      assert_receive {:session_event,
                      %{
                        type: :turn_completed,
                        actor_id: "dm",
                        dice_results: [%{actor_id: "player-b"}]
                      }},
                     500

      assert_receive {:session_event,
                      %{
                        type: :dice_rolled,
                        actor_id: "player-b",
                        actor_name: "player-b",
                        dice: "1d20"
                      }},
                     500

      :ok = Director.stop_loop(pid)
    end

    test "DM dice requests for future player actions are ignored", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{
          "target_actor" => "player-b",
          "requests" => [
            %{
              "type" => "roll",
              "roller_actor_id" => "player-b",
              "dice" => "1d20",
              "reason" => "respuesta futura de Nox",
              "dc" => 14
            }
          ]
        })
      end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm", dice_results: []}},
                     500

      :ok = Director.stop_loop(pid)

      refute_receive {:session_event, %{type: :dice_rolled}}, 100
    end

    test "player next_actor can hand off directly to another player", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => "player-a"})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_player_response("player-a", %{"next_actor" => "player-b"})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_player_response("player-b")
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-a")
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => nil, "next_actor" => "dm"})
      end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "player-a"}}, 500
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "player-b"}}, 500
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500

      :ok = Director.stop_loop(pid)

      history = Director.turn_history(pid)
      assert Enum.map(history, & &1.actor_id) == ["dm", "player-a", "player-b", "dm"]
    end

    test "player wants_to_act can immediately keep initiative", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => "player-a"})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_player_response("player-a", %{"wants_to_act" => true})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_player_response("player-a", %{"wants_to_act" => false})
      end)
      |> Mox.expect(:complete, fn _prompt ->
        ok_initiative_claim_response("player-b")
      end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "player-a"}}, 500
      assert_receive {:session_event, %{type: :turn_completed, actor_id: "player-a"}}, 500

      :ok = Director.stop_loop(pid)

      assert Director.current_turn(pid) == :dm
      assert Director.pending_requests(pid) == []
    end
  end

  describe "human-controlled player input" do
    setup do
      session_id = "human-player-#{System.unique_integer([:positive])}"

      {:ok, pid} =
        start_director(
          session_id: session_id,
          dm_id: @dm_id,
          player_ids: @player_ids,
          seed: @seed,
          player_config: %{
            "player-a" => %{
              character_name: "Mira Ashvale",
              personality: "Wizard",
              controlled_by: :human
            },
            "player-b" => %{character_name: "Kael Bronzewick", personality: "Fighter"}
          }
        )

      :ok = Director.start_session(pid)
      Phoenix.PubSub.subscribe(pubsub_server(), "session:#{session_id}")

      sup_pid = Director.supervisor_pid(pid)
      dm_pid = RuntimeSupervisor.runtime_pid(sup_pid, :dm)
      Mox.allow(Dragonias.LLM.ClientMock, self(), dm_pid)

      %{pid: pid, session_id: session_id}
    end

    test "submit_human_turn queues off-turn input and marks the player pending", %{pid: pid} do
      assert {:ok, %{queued_count: 1, human_player_id: "player-a"}} =
               Director.submit_human_turn(pid, "Examino las runas de la puerta.")

      assert Director.pending_requests(pid) == ["player-a"]
    end

    test "queued input is consumed when the human player gets spotlight", %{pid: pid} do
      assert {:ok, %{queued_count: 1}} =
               Director.submit_human_turn(pid, "Me adelanto con la antorcha en alto.")

      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => nil, "next_actor" => nil})
      end)
      |> Mox.stub(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => nil, "next_actor" => "dm"})
      end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500

      assert_receive {:session_event,
                      %{
                        type: :turn_completed,
                        actor_id: "player-a",
                        spoken_text: "Me adelanto con la antorcha en alto."
                      }},
                     500

      assert Director.human_input_status(pid).queued_count == 0
      :ok = Director.stop_loop(pid)
    end

    test "human turn waits for submitted text when nothing is queued", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => "player-a", "next_actor" => "player-a"})
      end)
      |> Mox.stub(:complete, fn _prompt ->
        ok_dm_response(%{"target_actor" => nil, "next_actor" => "dm"})
      end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 500

      assert_receive {:session_event,
                      %{
                        type: :human_input_status,
                        human_player_id: "player-a",
                        awaiting_player_id: "player-a",
                        queued_count: 0
                      }},
                     500

      refute_receive {:session_event, %{type: :turn_completed, actor_id: "player-a"}}, 75

      assert {:ok, %{awaiting_player_id: nil}} =
               Director.submit_human_turn(pid, "Pregunto quién ha tallado esas runas.")

      assert_receive {:session_event,
                      %{
                        type: :turn_completed,
                        actor_id: "player-a",
                        spoken_text: "Pregunto quién ha tallado esas runas."
                      }},
                     500

      :ok = Director.stop_loop(pid)
    end
  end

  describe "error recovery" do
    setup do
      session_id = "loop-retry-#{System.unique_integer([:positive])}"

      {:ok, pid} =
        start_director(
          session_id: session_id,
          dm_id: @dm_id,
          player_ids: @player_ids,
          seed: @seed
        )

      :ok = Director.start_session(pid)

      Phoenix.PubSub.subscribe(pubsub_server(), "session:#{session_id}")

      sup_pid = Director.supervisor_pid(pid)

      dm_pid = RuntimeSupervisor.runtime_pid(sup_pid, :dm)
      pa_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-a"})
      pb_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-b"})

      for rpid <- [dm_pid, pa_pid, pb_pid] do
        Mox.allow(Dragonias.LLM.ClientMock, self(), rpid)
      end

      %{pid: pid, session_id: session_id}
    end

    test "retry once on error, then succeed", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt -> {:error, :timeout} end)
      |> Mox.expect(:complete, fn _prompt -> ok_dm_response() end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed}}, 500
    end

    test "skip after two failures and publish turn_failed", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, 2, fn _prompt -> {:error, :timeout} end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_failed}}, 500
    end

    test "loop continues after skip", %{pid: pid} do
      # DM fails twice → skip → DM goes again (new round) → succeeds
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, 2, fn _prompt -> {:error, :timeout} end)
      |> Mox.expect(:complete, fn _prompt -> ok_dm_response() end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_failed}}, 500
      assert_receive {:session_event, %{type: :turn_completed}}, 500
    end
  end

  describe "late message discard" do
    test ":run_turn after stop_loop is silently discarded" do
      session_id = "loop-late-#{System.unique_integer([:positive])}"

      {:ok, pid} =
        start_director(
          session_id: session_id,
          dm_id: @dm_id,
          player_ids: @player_ids,
          seed: @seed
        )

      :ok = Director.start_session(pid)
      :ok = Director.start_loop(pid)
      :ok = Director.stop_loop(pid)

      Phoenix.PubSub.subscribe(pubsub_server(), "session:#{session_id}")

      refute_receive {:session_event, %{type: :turn_completed}}, 100
      refute_receive {:session_event, %{type: :turn_failed}}, 100

      assert Director.phase(pid) == :active
      assert Director.loop_active?(pid) == false
    end
  end

  describe "pause and resume loop" do
    setup do
      session_id = "loop-pause-#{System.unique_integer([:positive])}"

      {:ok, pid} =
        start_director(
          session_id: session_id,
          dm_id: @dm_id,
          player_ids: @player_ids,
          seed: @seed
        )

      :ok = Director.start_session(pid)

      Phoenix.PubSub.subscribe(pubsub_server(), "session:#{session_id}")

      sup_pid = Director.supervisor_pid(pid)

      dm_pid = RuntimeSupervisor.runtime_pid(sup_pid, :dm)
      pa_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-a"})
      pb_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-b"})

      for rpid <- [dm_pid, pa_pid, pb_pid] do
        Mox.allow(Dragonias.LLM.ClientMock, self(), rpid)
      end

      %{pid: pid, session_id: session_id}
    end

    test "pause stops advancement, resume restarts", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt -> ok_dm_response() end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed}}, 500
      assert length(Director.turn_history(pid)) == 1

      :ok = Director.pause_loop(pid)

      refute_receive {:session_event, %{type: :turn_completed}}, 100

      Dragonias.LLM.ClientMock
      |> Mox.expect(:complete, fn _prompt -> ok_dm_response() end)

      :ok = Director.start_loop(pid)

      assert_receive {:session_event, %{type: :turn_completed}}, 500
      assert length(Director.turn_history(pid)) == 2
    end
  end

  describe "SessionSupervisor — start_session/1" do
    test "starts Director under DynamicSupervisor with Registry name" do
      session_id = "sup-session-#{System.unique_integer([:positive])}"

      assert {:ok, _pid} =
               Dragonias.Session.SessionSupervisor.start_session(
                 session_id: session_id,
                 dm_id: @dm_id,
                 player_ids: @player_ids,
                 seed: @seed,
                 llm_client: Dragonias.Test.StaticLLMClient
               )

      [{pid, _}] = Registry.lookup(Dragonias.Session.Registry, session_id)
      assert Process.alive?(pid)
      assert Director.phase(pid) == :active

      :ok = Director.stop_loop(pid)
    end

    test "lookup via Registry returns same Director PID" do
      session_id = "sup-lookup-#{System.unique_integer([:positive])}"

      {:ok, director_pid} =
        Dragonias.Session.SessionSupervisor.start_session(
          session_id: session_id,
          dm_id: @dm_id,
          player_ids: @player_ids,
          seed: @seed,
          llm_client: Dragonias.Test.StaticLLMClient
        )

      [{registered_pid, _}] = Registry.lookup(Dragonias.Session.Registry, session_id)
      assert registered_pid == director_pid

      :ok = Director.stop_loop(director_pid)
    end

    test "duplicate session_id returns error" do
      session_id = "sup-dup-#{System.unique_integer([:positive])}"

      {:ok, pid} =
        Dragonias.Session.SessionSupervisor.start_session(
          session_id: session_id,
          dm_id: @dm_id,
          player_ids: @player_ids,
          seed: @seed,
          llm_client: Dragonias.Test.StaticLLMClient
        )

      assert {:error, _} =
               Dragonias.Session.SessionSupervisor.start_session(
                 session_id: session_id,
                 dm_id: @dm_id,
                 player_ids: @player_ids,
                 seed: @seed,
                 llm_client: Dragonias.Test.StaticLLMClient
               )

      :ok = Director.stop_loop(pid)
    end
  end
end
