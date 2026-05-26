defmodule Dragonias.Session.Runtime.DmRuntime do
  @moduledoc """
  DM runtime GenServer. Owns DM-private context (hidden lore, monster stats)
  and builds visibility-scoped packets for DM turns.

  The DM frames the world, but the Director may route spotlight between players
  without requiring a DM turn between every character beat.
  """

  use GenServer

  @behaviour Dragonias.Session.Runtime

  alias Dragonias.LLM.Validator
  alias Dragonias.LLM.Contracts.ActionEnvelope
  alias Dragonias.Session.Dice

  defstruct [
    :session_id,
    :actor_id,
    :llm_client,
    :personality,
    :scenario,
    private_facts: [],
    shared_facts: []
  ]

  def start_link(opts) do
    GenServer.start_link(__MODULE__, opts, Keyword.take(opts, [:name]))
  end

  @impl Dragonias.Session.Runtime
  def put_private_fact(pid, fact) do
    GenServer.call(pid, {:put_private_fact, fact})
  end

  @impl Dragonias.Session.Runtime
  def packet(pid) do
    GenServer.call(pid, :packet)
  end

  @impl Dragonias.Session.Runtime
  def take_turn(pid, context) do
    GenServer.call(pid, {:take_turn, context}, 60_000)
  end

  @impl GenServer
  def init(opts) do
    state = %__MODULE__{
      session_id: Keyword.fetch!(opts, :session_id),
      actor_id: Keyword.fetch!(opts, :actor_id),
      llm_client: Keyword.get(opts, :llm_client),
      personality: Keyword.get(opts, :personality),
      scenario: Keyword.get(opts, :scenario),
      private_facts: [],
      shared_facts: Keyword.get(opts, :shared_facts, [])
    }

    {:ok, state}
  end

  @impl GenServer
  def handle_call({:put_private_fact, fact}, _from, state) do
    normalized = normalize_fact(fact)
    new_state = update_in(state.private_facts, &[normalized | &1])
    {:reply, :ok, new_state}
  end

  @impl GenServer
  def handle_call(:packet, _from, state) do
    packet = %{
      session_id: state.session_id,
      actor_id: state.actor_id,
      private_facts: Enum.reverse(state.private_facts),
      shared_facts: Enum.reverse(state.shared_facts)
    }

    {:reply, packet, state}
  end

  @impl GenServer
  def handle_call({:take_turn, context}, _from, state) do
    result = execute_turn(state, context)
    {:reply, result, state}
  end

  require Logger

  @max_retries 2

  defp execute_turn(state, context) do
    prompt = build_dm_prompt(state, context)
    execute_with_retry(state, prompt, @max_retries)
  end

  defp execute_with_retry(state, prompt, retries) do
    case state.llm_client.complete(prompt) do
      {:ok, %{"choices" => [%{"message" => %{"content" => content}} | _]}}
      when is_binary(content) ->
        validate_content(:dm, content, state)

      {:ok, %{"choices" => [%{"message" => %{"content" => content}} | _]}} when is_map(content) ->
        validate_content(:dm, content, state)

      {:ok, response} when is_map(response) ->
        validate_content(:dm, response, state)

      {:ok, response} when is_binary(response) ->
        validate_content(:dm, response, state)

      {:error, %{reason: :empty_content}} when retries > 0 ->
        Logger.warning("[DmRuntime] Empty content from LLM, retrying (#{retries} left)")
        Process.sleep(500)
        execute_with_retry(state, prompt, retries - 1)

      {:error, reason} ->
        Logger.error("[DmRuntime] LLM failed: #{inspect(reason)}")
        {:error, {:llm_failed, reason}}

      {:ok, _unexpected} ->
        if retries > 0 do
          Logger.warning("[DmRuntime] Unexpected response format, retrying (#{retries} left)")
          Process.sleep(500)
          execute_with_retry(state, prompt, retries - 1)
        else
          Logger.error("[DmRuntime] Unexpected response format, retries exhausted")
          {:error, {:llm_failed, :unexpected_response_format}}
        end
    end
  end

  defp validate_content(role, content, state) do
    case Validator.validate_and_repair(role, content, llm_client: state.llm_client) do
      {:ok, %ActionEnvelope{} = envelope} ->
        {:ok, envelope}

      {:error, reason} ->
        {:error, {:validation_failed, reason}}
    end
  end

  defp build_dm_prompt(state, context) do
    private_facts_text =
      state.private_facts
      |> Enum.reverse()
      |> Enum.map(fn fact -> "- [#{fact.id}] #{fact.text}" end)
      |> Enum.join("\n")

    shared_facts_text =
      Map.get(context, :shared_facts, [])
      |> Enum.map(fn
        %{id: id, text: text} -> "- [#{id}] #{text}"
        %{key: k, value: v} -> "- [#{k}] #{v}"
        fact -> "- #{inspect(fact)}"
      end)
      |> Enum.join("\n")

    scenario_text =
      case Map.get(context, :scenario) do
        nil -> ""
        scenario when is_binary(scenario) -> "Scenario: #{scenario}"
        scenario -> "Scenario: #{inspect(scenario)}"
      end

    player_ids = Map.get(context, :player_ids, [])
    player_config = Map.get(context, :player_config, %{})
    pending = Map.get(context, :pending_requests, [])
    dice_results_text = format_dice_results(Map.get(context, :dice_results, []))
    turn_history = Map.get(context, :turn_history, [])

    turn_history_text =
      turn_history
      |> Enum.map(&format_history_entry(&1, player_config))
      |> Enum.join("\n")

    opening_instruction =
      if turn_history == [] do
        "OPENING TURN: A neutral prologue may already be visible, but no DM scene has happened yet. Your first turn must frame the concrete situation before any player acts: describe where the party is, what they immediately perceive, what is at stake, and one or two clear ways to engage. Do not request rolls on this opening beat; only hand spotlight to a specific player after enough context is on screen.\n\n"
      else
        ""
      end

    players_list =
      player_ids
      |> Enum.map(fn pid ->
        case Map.get(player_config, pid) do
          %{character_name: name} -> "#{name} (#{pid})"
          _ -> pid
        end
      end)
      |> Enum.join(", ")

    pending_list =
      if pending == [] do
        "None"
      else
        pending
        |> Enum.map(fn pid ->
          case Map.get(player_config, pid) do
            %{character_name: name} -> "#{name} (#{pid})"
            _ -> pid
          end
        end)
        |> Enum.join(", ")
      end

    system_content =
      "You are the Dungeon Master of this adventure. Personality: #{state.personality || "Neutral narrator"}.\n" <>
        "#{scenario_text}\n\n" <>
        "DM Private Facts (secret knowledge only you have):\n#{if private_facts_text == "", do: "None", else: private_facts_text}\n\n" <>
        "Shared Facts (known to everyone):\n#{if shared_facts_text == "", do: "None", else: shared_facts_text}\n\n" <>
        "Turn History:\n#{if turn_history_text == "", do: "No turns yet", else: turn_history_text}\n\n" <>
        "Recent Dice Results:\n#{if dice_results_text == "", do: "None", else: dice_results_text}\n\n" <>
        "Available Players: #{players_list}\n" <>
        "Players requesting to act: #{pending_list}\n\n" <>
        opening_instruction <>
        "You MUST respond with a valid JSON object only, with no markdown fences, with these fields:\n" <>
        "  - actor_id: \"dm\"\n" <>
        "  - intent: what you are doing (e.g. \"narrate_scene\", \"describe_event\", \"call_on_player\")\n" <>
        "  - spoken_text: your narration MIXING inner thoughts and spoken words. Use *italics* for internal monologue/thoughts and normal text for what others hear. Example: *Hmm... these adventurers look naive. I'll test them.* Welcome, brave souls! The dungeon awaits. Be creative and vivid — make it feel like a real person narrating with personality.\n" <>
        "  - reasoning_summary: brief note of why you chose this action\n" <>
        "  - state_updates: array of {op: \"append_fact\", scope: \"shared\"|\"dm\", key: \"...\", value: \"...\"}\n" <>
        "  - requests: array. Use [] unless mechanics must decide an uncertain player action. DM roll requests MUST name the player who rolls with roller_actor_id or target_actor, e.g. [{type: \"roll\", roller_actor_id: \"player-a\", dice: \"1d20\", reason: \"tirada de Percepción de Mira\", dc: 15, modifier: 2}] or damage dice like [{type: \"roll\", roller_actor_id: \"player-a\", dice: \"2d6 1d4\", reason: \"daño del arma\"}].\n" <>
        "  - next_actor: \"dm\", a player_id who should react/intervene next, or null to let the Director choose from pending initiative\n" <>
        "  - target_actor: legacy DM handoff. Set it to the same player_id as next_actor when handing spotlight to a player; otherwise null\n\n" <>
        "DICE RULES: Request a roll for attacks, saving throws, skill checks, contested risky actions, and damage only when a concrete player action has already been declared in the latest turn. Never roll for what a player might do next, for a response they have not chosen yet, or for a vague situation. In those cases set next_actor to that player and requests to []. Never request an ownerless DM roll; include roller_actor_id or target_actor for the player who is rolling. Do not narrate success/failure before dice are rolled. When Recent Dice Results are present, adjudicate the result using total, DC, outcome, and stakes, then do not request the same roll again.\n\n" <>
        "IMPORTANT: Frame the world, but do not force DM/player alternation. " <>
        "Let player characters interrupt, answer each other, or seize spotlight when it creates a better scene. " <>
        "If players are requesting to act, strongly consider handing initiative to one of them via next_actor. " <>
        "If no player needs to act right now, set next_actor to \"dm\" or null and continue narrating.\n\n" <>
        "You MUST write ALL your responses (spoken_text, reasoning_summary, etc.) in Spanish, regardless of the language used in the personality or scenario description."

    %{
      model: Application.get_env(:dragonias, :llm_model, "google/gemini-2.5-flash-lite-preview"),
      messages: [%{role: "system", content: system_content}],
      response_format: %{type: "json_object"}
    }
  end

  defp format_history_entry(entry, player_config) do
    actor = entry[:actor_id] || entry["actor_id"]
    spoken = entry[:spoken_text] || entry["spoken_text"]

    display_name =
      case Map.get(player_config, actor) do
        %{character_name: name} -> "#{name} (#{actor})"
        _ -> if actor == "dm", do: "DM", else: actor
      end

    dice_text = format_dice_results(entry[:dice_results] || entry["dice_results"] || [])

    if dice_text == "" do
      "- #{display_name}: #{spoken}"
    else
      "- #{display_name}: #{spoken}\n  Dados: #{dice_text}"
    end
  end

  defp format_dice_results([]), do: ""

  defp format_dice_results(results) do
    results
    |> Enum.map_join("\n", fn result ->
      reason = result[:reason] || result["reason"] || "tirada"
      "- #{reason}: #{Dice.format_result(result)}"
    end)
  end

  defp normalize_fact(fact) do
    %{id: fact[:id] || fact.id, text: fact[:text] || fact.text}
  end
end
