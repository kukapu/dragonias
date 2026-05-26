defmodule DragoniasWeb.SpectatorLiveTest do
  use DragoniasWeb.ConnCase, async: true

  import Phoenix.LiveViewTest

  alias Dragonias.Session.Director

  @session_id "spectator-session-1"

  describe "spectator live view" do
    test "mounts and shows spectator-safe projection" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/#{@session_id}")

      assert has_element?(view, "#spectator-#{@session_id}")
      assert has_element?(view, "#spectator-chat[phx-hook='ScrollControl']")
      assert has_element?(view, "#spectator-chat button[data-scroll-resume]", "Bajar al final")
      assert has_element?(view, "#dice-history-#{@session_id}[phx-hook='DiceHistoryNav']")
      assert has_element?(view, "#dice-history-toggle", "Dados")
      assert has_element?(view, "#dice-history-overlay")
      assert has_element?(view, "#spectator-events")
      refute has_element?(view, "#human-input-form")
      assert count_occurrences(render(view), "Esperando jugador") == 4
    end

    test "shows initial empty state when no events exist" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/#{@session_id}")

      refute render(view) =~ "Phase:"
      refute render(view) =~ "Session Spectator"
      refute has_element?(view, ".spectator-event")
    end

    test "updates when PubSub broadcasts a turn_completed event" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/#{@session_id}")

      Phoenix.PubSub.broadcast(
        Dragonias.pubsub_server(),
        "session:#{@session_id}",
        {:session_event,
         %{
           type: :turn_completed,
           actor_id: "dm",
           actor_name: "Dungeon Master",
           intent: "narrate_scene",
           spoken_text: "The torches flicker as the crypt wakes."
         }}
      )

      html = render(view)
      assert html =~ "The torches flicker as the crypt wakes."
      assert has_element?(view, ".spectator-event")
    end

    test "renders session_started as a story context box" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/#{@session_id}")

      Phoenix.PubSub.broadcast(
        Dragonias.pubsub_server(),
        "session:#{@session_id}",
        {:session_event,
         %{
           id: "session-intro-test",
           type: :session_started,
           actor_id: "system",
           actor_name: "Prólogo",
           actor_role: "Contexto",
           text: "Prólogo: la aventura empieza ante una ruina subterránea.",
           players: [%{id: "player-a", name: "Mira Ashvale", role: "Wizard"}]
         }}
      )

      html = render(view)
      assert html =~ "Prólogo"
      assert html =~ "Contexto"
      assert html =~ "la aventura empieza"
      assert html =~ "Mira Ashvale"
    end

    test "loads story context when session started before the live view mounts" do
      session_id = "spectator-intro-#{System.unique_integer([:positive])}"
      name = {:via, Registry, {Dragonias.Session.Registry, session_id}}

      {:ok, pid} =
        Director.start_link(
          name: name,
          session_id: session_id,
          dm_id: "dm",
          player_ids: ["player-a"],
          seed: "seed-#{session_id}",
          llm_client: Dragonias.Test.StaticLLMClient,
          scenario: "Dragon's Lair",
          player_config: %{
            "player-a" => %{character_name: "Kael Bronzewick", personality: "Fighter"}
          }
        )

      :ok = Director.start_session(pid)

      {:ok, view, _html} = live(conn(), ~p"/sessions/#{session_id}")

      html = render(view)
      assert html =~ "Prólogo"
      assert html =~ "territorio de un dragón"
      assert html =~ "Kael Bronzewick"
    end

    test "loads completed DM scene when it happened before the live view mounts" do
      session_id = "spectator-history-#{System.unique_integer([:positive])}"
      name = {:via, Registry, {Dragonias.Session.Registry, session_id}}
      Phoenix.PubSub.subscribe(Dragonias.pubsub_server(), "session:#{session_id}")

      {:ok, pid} =
        Director.start_link(
          name: name,
          session_id: session_id,
          dm_id: "dm",
          player_ids: ["player-a"],
          seed: "seed-#{session_id}",
          llm_client: Dragonias.Test.StaticLLMClient,
          scenario: "Dungeon Crawl",
          player_config: %{
            "player-a" => %{character_name: "Lyra Quickstep", personality: "Bard"}
          }
        )

      :ok = Director.start_session(pid)
      :ok = Director.start_loop(pid)

      assert_receive {:session_event,
                      %{type: :turn_completed, actor_id: "dm", spoken_text: "La escena avanza."}},
                     500

      {:ok, view, _html} = live(conn(), ~p"/sessions/#{session_id}")

      html = render(view)
      assert html =~ "Prólogo"
      assert html =~ "Dungeon Master"
      assert html =~ "La escena avanza."

      :ok = Director.stop_loop(pid)
    end

    test "hidden/private data does not appear in rendered output" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/#{@session_id}")

      Phoenix.PubSub.broadcast(
        Dragonias.pubsub_server(),
        "session:#{@session_id}",
        {:session_event,
         %{
           type: :turn_completed,
           actor_id: "dm",
           actor_name: "Dungeon Master",
           intent: "narrate_scene",
           spoken_text: "The dragon breathes fire"
         }}
      )

      html = render(view)
      assert html =~ "The dragon breathes fire"
      refute has_element?(view, ".spectator-event-private")
    end

    test "projection update adds new events to the spectator view" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/#{@session_id}")

      Phoenix.PubSub.broadcast(
        Dragonias.pubsub_server(),
        "session:#{@session_id}",
        {:session_event,
         %{
           type: :turn_completed,
           actor_id: "player-a",
           actor_name: "Aragorn",
           actor_role: "Ranger",
           intent: "investigate",
           spoken_text: "Player A examines the door"
         }}
      )

      html = render(view)
      assert html =~ "Player A examines the door"
    end

    test "human-controlled sessions show composer and queue submitted text" do
      session_id = "spectator-human-#{System.unique_integer([:positive])}"
      name = {:via, Registry, {Dragonias.Session.Registry, session_id}}

      {:ok, pid} =
        Director.start_link(
          name: name,
          session_id: session_id,
          dm_id: "dm",
          player_ids: ["player-a"],
          seed: "seed-#{session_id}",
          llm_client: Dragonias.Test.StaticLLMClient,
          scenario: "Dungeon Crawl",
          player_config: %{
            "player-a" => %{
              character_name: "Mira Ashvale",
              personality: "Wizard",
              controlled_by: :human
            }
          }
        )

      :ok = Director.start_session(pid)

      {:ok, view, _html} = live(conn(), ~p"/sessions/#{session_id}")

      assert has_element?(view, "#human-input-form")
      assert render(view) =~ "Puedes escribir como Mira Ashvale"

      view
      |> form("#human-input-form", human_input: %{"text" => "Levanto la mano y pido silencio."})
      |> render_submit()

      assert Director.pending_requests(pid) == ["player-a"]
      assert Director.human_input_status(pid).queued_count == 1
      assert render(view) =~ "1 en cola"
    end
  end

  describe "turn_completed and turn_failed events" do
    test "renders turn_completed event with spoken text" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/#{@session_id}")

      Phoenix.PubSub.broadcast(
        Dragonias.pubsub_server(),
        "session:#{@session_id}",
        {:session_event,
         %{
           type: :turn_completed,
           actor_id: "dm",
           intent: "narrate_scene",
           spoken_text: "The torches flicker as the crypt wakes."
         }}
      )

      html = render(view)
      assert html =~ "The torches flicker as the crypt wakes."
      assert has_element?(view, ".spectator-event")
    end

    test "renders turn_failed event" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/#{@session_id}")

      Phoenix.PubSub.broadcast(
        Dragonias.pubsub_server(),
        "session:#{@session_id}",
        {:session_event,
         %{
           type: :turn_failed,
           actor_id: "player-a",
           reason: :llm_failed
         }}
      )

      html = render(view)
      assert html =~ "Failed"
      assert has_element?(view, ".spectator-event")
    end

    test "renders dice_rolled event in modal and history overlay without chat card" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/#{@session_id}")

      Phoenix.PubSub.broadcast(
        Dragonias.pubsub_server(),
        "session:#{@session_id}",
        {:session_event,
         %{
           type: :dice_rolled,
           actor_id: "player-a",
           actor_name: "Thorin",
           dice: "2d6+1d4",
           total: 11,
           dc: 8,
           outcome: :success,
           summary: "2d6+1d4 [2d6: 4, 5; 1d4: 2] = 11 vs DC 8 (success)"
         }}
      )

      html = render(view)
      assert html =~ "Thorin"
      assert html =~ "2d6+1d4"
      assert has_element?(view, "#dice-roll-modal")
      refute has_element?(view, ".spectator-event")
      assert html =~ "Histórico de dados"
      assert has_element?(view, "#dice-history-overlay")
    end

    test "renders dice results inline inside turn_completed event" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/#{@session_id}")

      Phoenix.PubSub.broadcast(
        Dragonias.pubsub_server(),
        "session:#{@session_id}",
        {:session_event,
         %{
           type: :turn_completed,
           actor_id: "player-a",
           actor_name: "Thorin",
           intent: "attack",
           spoken_text: "Lanzo mi hacha.",
           dice_results: [
             %{
               actor_id: "player-a",
               actor_name: "Thorin",
               expression: "2d6+1d4",
               reason: "daño del ataque",
               total: 11,
               dc: 8,
               outcome: :success,
               summary: "2d6+1d4 [2d6: 4, 5; 1d4: 2] = 11 vs DC 8 (success)"
             }
           ]
         }}
      )

      html = render(view)
      assert html =~ "Lanzo mi hacha."
      assert html =~ "Tirada"
      assert html =~ "daño del ataque"
      assert html =~ "2d6+1d4"
      assert has_element?(view, ".spectator-event")
    end

    test "links dice history entries to their inline roll position" do
      {:ok, view, _html} = live(conn(), ~p"/sessions/#{@session_id}")

      Phoenix.PubSub.broadcast(
        Dragonias.pubsub_server(),
        "session:#{@session_id}",
        {:session_event,
         %{
           id: "dice-roll-history-test",
           type: :dice_rolled,
           actor_id: "player-a",
           actor_name: "Thorin",
           reason: "daño del ataque",
           dice: "2d6+1d4",
           total: 11,
           dc: 8,
           outcome: :success,
           summary: "2d6+1d4 [2d6: 4, 5; 1d4: 2] = 11 vs DC 8 (success)"
         }}
      )

      Phoenix.PubSub.broadcast(
        Dragonias.pubsub_server(),
        "session:#{@session_id}",
        {:session_event,
         %{
           type: :turn_completed,
           actor_id: "player-a",
           actor_name: "Thorin",
           intent: "attack",
           spoken_text: "Lanzo mi hacha.",
           dice_results: [
             %{
               event_id: "dice-roll-history-test",
               actor_id: "player-a",
               actor_name: "Thorin",
               expression: "2d6+1d4",
               reason: "daño del ataque",
               total: 11,
               dc: 8,
               outcome: :success,
               summary: "2d6+1d4 [2d6: 4, 5; 1d4: 2] = 11 vs DC 8 (success)"
             }
           ]
         }}
      )

      assert has_element?(
               view,
               "#dice-history-overlay button[data-roll-target='dice-result-dice-roll-history-test']"
             )

      assert has_element?(
               view,
               "#dice-result-dice-roll-history-test[data-roll-id='dice-roll-history-test']"
             )
    end
  end

  defp conn do
    Phoenix.ConnTest.build_conn()
  end

  defp count_occurrences(text, pattern) do
    text
    |> String.split(pattern)
    |> length()
    |> Kernel.-(1)
  end
end
