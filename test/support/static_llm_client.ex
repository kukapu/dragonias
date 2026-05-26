defmodule Dragonias.Test.StaticLLMClient do
  @moduledoc false

  @behaviour Dragonias.LLM.Client

  @impl Dragonias.LLM.Client
  def complete(_prompt) do
    content =
      %{
        "actor_id" => "dm",
        "intent" => "narrate_scene",
        "spoken_text" => "La escena avanza.",
        "reasoning_summary" => "Mantener el loop vivo en tests sin Mox.",
        "state_updates" => [],
        "requests" => [],
        "target_actor" => nil,
        "next_actor" => "dm"
      }
      |> Jason.encode!()

    {:ok, %{"choices" => [%{"message" => %{"content" => content}}]}}
  end
end
