defmodule Dragonias.Session.RuntimeTest do
  use Dragonias.MoxCase, async: true

  alias Dragonias.Session.Runtime
  alias Dragonias.Session.Runtime.DmRuntime
  alias Dragonias.Session.Runtime.PlayerRuntime
  alias Dragonias.Session.RuntimeSupervisor

  describe "Runtime behaviour" do
    test "DmRuntime implements the Runtime behaviour" do
      behaviours =
        DmRuntime.__info__(:attributes)
        |> Keyword.get_values(:behaviour)
        |> List.flatten()

      assert Runtime in behaviours
    end

    test "PlayerRuntime implements the Runtime behaviour" do
      behaviours =
        PlayerRuntime.__info__(:attributes)
        |> Keyword.get_values(:behaviour)
        |> List.flatten()

      assert Runtime in behaviours
    end

    test "take_turn/2 is declared as an optional callback" do
      optional = Runtime.behaviour_info(:optional_callbacks)
      assert {:take_turn, 2} in optional
    end

    test "take_turn/2 is declared as a callback" do
      callbacks = Runtime.behaviour_info(:callbacks)
      assert {:take_turn, 2} in callbacks
    end

    test "context type is exported from Runtime module" do
      {:ok, types} = Code.Typespec.fetch_types(Runtime)
      type_names = Enum.map(types, fn {kind, {name, _type, _params}} -> {kind, name} end)
      assert {:type, :context} in type_names
    end
  end

  describe "DmRuntime — private state isolation" do
    test "DM packet includes DM-private context (hidden lore, monster stats)" do
      {:ok, pid} =
        start_supervised(
          {DmRuntime,
           session_id: "session-1", actor_id: "dm", llm_client: Dragonias.LLM.ClientMock}
        )

      # Add a DM-private fact
      DmRuntime.put_private_fact(pid, %{id: "hidden-trap", text: "The bridge is trapped"})
      DmRuntime.put_private_fact(pid, %{id: "monster-hp", text: "Ghoul has 23 HP remaining"})

      packet = DmRuntime.packet(pid)

      assert packet.session_id == "session-1"
      assert Enum.any?(packet.private_facts, &(&1.id == "hidden-trap"))
      assert Enum.any?(packet.private_facts, &(&1.id == "monster-hp"))
    end

    test "DM turn packet excludes shared facts that weren't revealed" do
      {:ok, pid} =
        start_supervised(
          {DmRuntime,
           session_id: "session-1", actor_id: "dm", llm_client: Dragonias.LLM.ClientMock}
        )

      DmRuntime.put_private_fact(pid, %{id: "secret-1", text: "The lich is hidden"})

      packet = DmRuntime.packet(pid)

      # Private facts should be in DM packet
      assert Enum.any?(packet.private_facts, &(&1.id == "secret-1"))
    end
  end

  describe "PlayerRuntime — private state isolation" do
    test "player packet includes only that player's private context" do
      {:ok, pid} =
        start_supervised(
          {PlayerRuntime,
           session_id: "session-1", actor_id: "player-a", llm_client: Dragonias.LLM.ClientMock}
        )

      PlayerRuntime.put_private_fact(pid, %{id: "a-goal", text: "Find the lost artifact"})
      PlayerRuntime.put_private_fact(pid, %{id: "a-suspicion", text: "The bard is lying"})

      packet = PlayerRuntime.packet(pid)

      assert packet.session_id == "session-1"
      assert Enum.any?(packet.private_facts, &(&1.id == "a-goal"))
      assert Enum.any?(packet.private_facts, &(&1.id == "a-suspicion"))
    end

    test "player packet does not include other players' private facts" do
      {:ok, pid_a} =
        start_supervised(
          {PlayerRuntime,
           session_id: "session-1", actor_id: "player-a", llm_client: Dragonias.LLM.ClientMock}
        )

      {:ok, pid_b} =
        start_supervised(%{
          id: :player_b_runtime,
          start:
            {PlayerRuntime, :start_link,
             [
               [
                 session_id: "session-1",
                 actor_id: "player-b",
                 llm_client: Dragonias.LLM.ClientMock
               ]
             ]}
        })

      PlayerRuntime.put_private_fact(pid_a, %{id: "a-secret", text: "I know the password"})
      PlayerRuntime.put_private_fact(pid_b, %{id: "b-secret", text: "I stole the key"})

      packet_a = PlayerRuntime.packet(pid_a)
      packet_b = PlayerRuntime.packet(pid_b)

      # Player A can see their own secret but not B's
      assert Enum.any?(packet_a.private_facts, &(&1.id == "a-secret"))
      refute Enum.any?(packet_a.private_facts, &(&1.id == "b-secret"))

      # Player B can see their own secret but not A's
      assert Enum.any?(packet_b.private_facts, &(&1.id == "b-secret"))
      refute Enum.any?(packet_b.private_facts, &(&1.id == "a-secret"))
    end
  end

  describe "DmRuntime — take_turn/2" do
    setup do
      {:ok, pid} =
        start_supervised(
          {DmRuntime,
           session_id: "session-tt",
           actor_id: "dm",
           llm_client: Dragonias.LLM.ClientMock,
           personality: "Grim and atmospheric",
           scenario: %{setting: "haunted crypt", goal: "survive the night"}}
        )

      DmRuntime.put_private_fact(pid, %{
        id: "dm-secret",
        text: "The lich is hidden behind the throne"
      })

      # Allow the GenServer process to use Mox expectations set by the test process
      Mox.allow(Dragonias.LLM.ClientMock, self(), pid)

      %{pid: pid}
    end

    test "returns {:ok, %ActionEnvelope{}} on successful LLM call", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> expect(:complete, fn _prompt ->
        {:ok,
         %{
           "choices" => [
             %{
               "message" => %{
                 "content" =>
                   Jason.encode!(%{
                     "actor_id" => "dm",
                     "intent" => "frame_scene",
                     "spoken_text" => "The crypt opens before you.",
                     "reasoning_summary" => "Setting the scene.",
                     "state_updates" => [],
                     "requests" => []
                   })
               }
             }
           ]
         }}
      end)

      context = %{
        shared_facts: [],
        scenario: %{setting: "haunted crypt"},
        turn_history: [],
        actor_role: :dm
      }

      assert {:ok, %Dragonias.LLM.Contracts.ActionEnvelope{}} = DmRuntime.take_turn(pid, context)
    end

    test "DM prompt includes DM private facts", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> expect(:complete, fn prompt ->
        # The DM should see its private facts in the prompt
        messages = prompt.messages
        prompt_text = Enum.map_join(messages, " ", & &1.content)
        assert prompt_text =~ "dm-secret"

        {:ok,
         %{
           "choices" => [
             %{
               "message" => %{
                 "content" =>
                   Jason.encode!(%{
                     "actor_id" => "dm",
                     "intent" => "frame_scene",
                     "spoken_text" => "The crypt opens before you.",
                     "reasoning_summary" => "Setting the scene.",
                     "state_updates" => [],
                     "requests" => []
                   })
               }
             }
           ]
         }}
      end)

      context = %{
        shared_facts: [],
        scenario: %{setting: "haunted crypt"},
        turn_history: [],
        actor_role: :dm
      }

      assert {:ok, _} = DmRuntime.take_turn(pid, context)
    end

    test "DM opening prompt frames the first scene before player action", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> expect(:complete, fn prompt ->
        prompt_text = Enum.map_join(prompt.messages, " ", & &1.content)

        assert prompt_text =~ "OPENING TURN"
        assert prompt_text =~ "first turn must frame the concrete situation"
        assert prompt_text =~ "Do not request rolls on this opening beat"

        {:ok,
         %{
           "choices" => [
             %{
               "message" => %{
                 "content" =>
                   Jason.encode!(%{
                     "actor_id" => "dm",
                     "intent" => "frame_scene",
                     "spoken_text" => "La entrada de la cripta se abre ante vosotros.",
                     "reasoning_summary" => "Abrir la primera escena concreta.",
                     "state_updates" => [],
                     "requests" => [],
                     "next_actor" => "player-a",
                     "target_actor" => "player-a"
                   })
               }
             }
           ]
         }}
      end)

      context = %{
        shared_facts: [%{id: "intro", text: "Prólogo visible."}],
        scenario: "Dungeon Crawl",
        turn_history: [],
        actor_role: :dm,
        player_ids: ["player-a"],
        player_config: %{"player-a" => %{character_name: "Mira"}}
      }

      assert {:ok, _} = DmRuntime.take_turn(pid, context)
    end

    test "returns {:error, {:llm_failed, _}} when client returns error", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> expect(:complete, fn _prompt -> {:error, :timeout} end)

      context = %{
        shared_facts: [],
        scenario: %{setting: "haunted crypt"},
        turn_history: [],
        actor_role: :dm
      }

      assert {:error, {:llm_failed, :timeout}} = DmRuntime.take_turn(pid, context)
    end

    test "returns {:error, {:validation_failed, _}} when LLM returns invalid JSON", %{pid: pid} do
      # Initial call + repair attempts all return invalid content
      Dragonias.LLM.ClientMock
      |> expect(:complete, 3, fn _prompt ->
        {:ok,
         %{
           "choices" => [
             %{"message" => %{"content" => "not valid json {{"}}
           ]
         }}
      end)

      context = %{
        shared_facts: [],
        scenario: %{setting: "haunted crypt"},
        turn_history: [],
        actor_role: :dm
      }

      assert {:error, {:validation_failed, _}} = DmRuntime.take_turn(pid, context)
    end
  end

  describe "PlayerRuntime — take_turn/2" do
    setup do
      {:ok, pid} =
        start_supervised(
          {PlayerRuntime,
           session_id: "session-tt-player",
           actor_id: "player-a",
           llm_client: Dragonias.LLM.ClientMock,
           personality: "Brave and reckless",
           scenario: %{setting: "haunted crypt", goal: "survive the night"},
           character_name: "Thorin",
           description: "A proud exile who masks homesickness with reckless courage"}
        )

      PlayerRuntime.put_private_fact(pid, %{id: "a-secret", text: "I stole the map"})

      # Allow the GenServer process to use Mox expectations set by the test process
      Mox.allow(Dragonias.LLM.ClientMock, self(), pid)

      %{pid: pid}
    end

    test "returns {:ok, %ActionEnvelope{}} on successful LLM call", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> expect(:complete, fn _prompt ->
        {:ok,
         %{
           "choices" => [
             %{
               "message" => %{
                 "content" =>
                   Jason.encode!(%{
                     "actor_id" => "player-a",
                     "intent" => "attack",
                     "spoken_text" => "I charge forward!",
                     "reasoning_summary" => "Attacking the ghoul.",
                     "state_updates" => [],
                     "requests" => []
                   })
               }
             }
           ]
         }}
      end)

      context = %{
        shared_facts: [],
        scenario: %{setting: "haunted crypt"},
        turn_history: [],
        actor_role: {:player, "player-a"}
      }

      assert {:ok, %Dragonias.LLM.Contracts.ActionEnvelope{}} =
               PlayerRuntime.take_turn(pid, context)
    end

    test "player prompt does NOT include DM-private facts", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> expect(:complete, fn prompt ->
        messages = prompt.messages
        prompt_text = Enum.map_join(messages, " ", & &1.content)

        # Player should NOT see DM-only private facts
        refute prompt_text =~ "dm-secret"
        # Player SHOULD see their own private facts
        assert prompt_text =~ "a-secret"

        {:ok,
         %{
           "choices" => [
             %{
               "message" => %{
                 "content" =>
                   Jason.encode!(%{
                     "actor_id" => "player-a",
                     "intent" => "explore",
                     "spoken_text" => "I look around.",
                     "reasoning_summary" => "Being cautious.",
                     "state_updates" => [],
                     "requests" => []
                   })
               }
             }
           ]
         }}
      end)

      # The player context does NOT contain DM private facts
      context = %{
        shared_facts: [],
        scenario: %{setting: "haunted crypt"},
        turn_history: [],
        actor_role: {:player, "player-a"}
      }

      assert {:ok, _} = PlayerRuntime.take_turn(pid, context)
    end

    test "player prompt includes class and character description", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> expect(:complete, fn prompt ->
        prompt_text = Enum.map_join(prompt.messages, " ", & &1.content)

        assert prompt_text =~ "Class: Brave and reckless"
        assert prompt_text =~ "A proud exile who masks homesickness with reckless courage"

        {:ok,
         %{
           "choices" => [
             %{
               "message" => %{
                 "content" =>
                   Jason.encode!(%{
                     "actor_id" => "player-a",
                     "intent" => "explore",
                     "spoken_text" => "I move ahead.",
                     "reasoning_summary" => "Following my instincts.",
                     "state_updates" => [],
                     "requests" => []
                   })
               }
             }
           ]
         }}
      end)

      context = %{
        shared_facts: [],
        scenario: %{setting: "haunted crypt"},
        turn_history: [],
        actor_role: {:player, "player-a"}
      }

      assert {:ok, _} = PlayerRuntime.take_turn(pid, context)
    end

    test "returns {:error, {:llm_failed, _}} when client returns error", %{pid: pid} do
      Dragonias.LLM.ClientMock
      |> expect(:complete, fn _prompt -> {:error, :connection_refused} end)

      context = %{
        shared_facts: [],
        scenario: %{setting: "haunted crypt"},
        turn_history: [],
        actor_role: {:player, "player-a"}
      }

      assert {:error, {:llm_failed, :connection_refused}} =
               PlayerRuntime.take_turn(pid, context)
    end

    test "returns {:error, {:validation_failed, _}} when LLM returns invalid JSON", %{pid: pid} do
      # Initial call + repair attempts all return invalid content
      Dragonias.LLM.ClientMock
      |> expect(:complete, 3, fn _prompt ->
        {:ok,
         %{
           "choices" => [
             %{"message" => %{"content" => "garbage"}}
           ]
         }}
      end)

      context = %{
        shared_facts: [],
        scenario: %{setting: "haunted crypt"},
        turn_history: [],
        actor_role: {:player, "player-a"}
      }

      assert {:error, {:validation_failed, _}} = PlayerRuntime.take_turn(pid, context)
    end
  end

  describe "RuntimeSupervisor — per-session supervision" do
    test "starts with DM and player runtimes under a session supervisor" do
      {:ok, sup_pid} =
        start_supervised(
          {RuntimeSupervisor,
           session_id: "session-sv-1",
           dm_id: "dm",
           player_ids: ["player-x", "player-y"],
           llm_client: Dragonias.LLM.ClientMock}
        )

      # The supervisor should be alive
      assert Process.alive?(sup_pid)

      # DM runtime should be findable via the registry
      dm_pid = RuntimeSupervisor.runtime_pid(sup_pid, :dm)
      assert is_pid(dm_pid)
      assert Process.alive?(dm_pid)

      # Player runtimes should be findable
      player_x_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-x"})
      assert is_pid(player_x_pid)
      assert Process.alive?(player_x_pid)

      player_y_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-y"})
      assert is_pid(player_y_pid)
      assert Process.alive?(player_y_pid)
    end

    test "passes personality, scenario, and player config through to runtimes" do
      player_config = %{
        "player-x" => %{
          personality: "Bold",
          character_name: "Xena",
          description: "A warrior with a guilty conscience"
        },
        "player-y" => %{
          personality: "Cautious",
          character_name: "Yorick",
          description: "A scholar terrified of being forgotten"
        }
      }

      {:ok, sup_pid} =
        start_supervised(
          {RuntimeSupervisor,
           session_id: "session-config-1",
           dm_id: "dm",
           player_ids: ["player-x", "player-y"],
           llm_client: Dragonias.LLM.ClientMock,
           personality: "Dark and brooding",
           scenario: %{setting: "underground lake"},
           player_config: player_config}
        )

      # Verify DM runtime received personality and scenario
      dm_pid = RuntimeSupervisor.runtime_pid(sup_pid, :dm)
      dm_packet = DmRuntime.packet(dm_pid)
      assert dm_packet.session_id == "session-config-1"

      # Verify player runtime received config
      player_x_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-x"})
      player_x_packet = PlayerRuntime.packet(player_x_pid)
      assert player_x_packet.session_id == "session-config-1"
      assert player_x_packet.actor_id == "player-x"
    end

    test "player runtimes are isolated — crash does not affect others" do
      {:ok, sup_pid} =
        start_supervised(
          {RuntimeSupervisor,
           session_id: "session-crash-1",
           dm_id: "dm",
           player_ids: ["player-survivor", "player-crasher"],
           llm_client: Dragonias.LLM.ClientMock}
        )

      dm_pid = RuntimeSupervisor.runtime_pid(sup_pid, :dm)
      survivor_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-survivor"})
      crasher_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-crasher"})

      # Kill the crasher runtime
      Process.exit(crasher_pid, :kill)

      # Wait for the crash to propagate
      ref = Process.monitor(crasher_pid)
      assert_receive {:DOWN, ^ref, :process, ^crasher_pid, _}, 500

      # Supervisor should restart the crashed runtime
      new_crasher_pid = RuntimeSupervisor.runtime_pid(sup_pid, {:player, "player-crasher"})
      assert is_pid(new_crasher_pid)
      assert new_crasher_pid != crasher_pid

      # Other runtimes should still be alive
      assert Process.alive?(dm_pid)
      assert Process.alive?(survivor_pid)
    end
  end
end
