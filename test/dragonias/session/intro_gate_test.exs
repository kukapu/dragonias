defmodule Dragonias.Session.IntroGateTest do
  use ExUnit.Case, async: false

  alias Dragonias.Session.Director
  alias Dragonias.Session.SessionSupervisor

  setup do
    previous_timeout = Application.get_env(:dragonias, :spectator_render_fallback_ms)
    Application.put_env(:dragonias, :spectator_render_fallback_ms, 1_000)

    on_exit(fn ->
      Application.put_env(:dragonias, :spectator_render_fallback_ms, previous_timeout)
    end)

    :ok
  end

  test "automatic session loop waits until the prologue is rendered" do
    session_id = "intro-gate-#{System.unique_integer([:positive])}"

    on_exit(fn ->
      Dragonias.Session.Registry
      |> Registry.lookup(session_id)
      |> Enum.each(fn {pid, _} ->
        if Process.alive?(pid), do: Director.stop_loop(pid)
      end)
    end)

    Phoenix.PubSub.subscribe(Dragonias.pubsub_server(), "session:#{session_id}")

    assert {:ok, pid} =
             SessionSupervisor.start_session(
               session_id: session_id,
               dm_id: "dm",
               player_ids: ["player-a", "player-b"],
               seed: "seed-#{session_id}",
               llm_client: Dragonias.Test.StaticLLMClient
             )

    assert_receive {:session_event,
                    %{type: :session_started, id: intro_event_id, actor_name: "Prólogo"}},
                   500

    refute_receive {:session_event, %{type: :turn_completed, actor_id: "dm"}}, 50
    assert Director.turn_history(pid) == []

    Director.mark_text_rendered(session_id, intro_event_id)

    assert_receive {:session_event,
                    %{
                      type: :turn_completed,
                      actor_id: "dm",
                      spoken_text: "La escena avanza."
                    }},
                   500
  end
end
