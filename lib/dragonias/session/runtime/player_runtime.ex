defmodule Dragonias.Session.Runtime.PlayerRuntime do
  @moduledoc """
  Player runtime GenServer. Owns per-player private context (goals, suspicions,
  secret knowledge) and builds visibility-scoped packets for player turns.

  Players can react, interrupt, hand off spotlight, or signal that they want to
  stay in the initiative queue.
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
    :character_name,
    :description,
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

  @impl Dragonias.Session.Runtime
  def consider_initiative(pid, context) do
    GenServer.call(pid, {:consider_initiative, context}, 60_000)
  end

  @impl GenServer
  def init(opts) do
    state = %__MODULE__{
      session_id: Keyword.fetch!(opts, :session_id),
      actor_id: Keyword.fetch!(opts, :actor_id),
      llm_client: Keyword.get(opts, :llm_client),
      personality: Keyword.get(opts, :personality),
      scenario: Keyword.get(opts, :scenario),
      character_name: Keyword.get(opts, :character_name),
      description: Keyword.get(opts, :description),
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

  @impl GenServer
  def handle_call({:consider_initiative, context}, _from, state) do
    result = execute_initiative_claim(state, context)
    {:reply, result, state}
  end

  require Logger

  @max_retries 2

  defp execute_turn(state, context) do
    prompt = build_player_prompt(state, context)
    execute_with_retry(state, prompt, @max_retries)
  end

  defp execute_initiative_claim(state, context) do
    prompt = build_initiative_prompt(state, context)
    execute_claim_with_retry(state, prompt, @max_retries)
  end

  defp execute_with_retry(state, prompt, retries) do
    case state.llm_client.complete(prompt) do
      {:ok, %{"choices" => [%{"message" => %{"content" => content}} | _]}}
      when is_binary(content) ->
        validate_content(:player, content, state)

      {:ok, %{"choices" => [%{"message" => %{"content" => content}} | _]}} when is_map(content) ->
        validate_content(:player, content, state)

      {:ok, response} when is_map(response) ->
        validate_content(:player, response, state)

      {:ok, response} when is_binary(response) ->
        validate_content(:player, response, state)

      {:error, %{reason: :empty_content}} when retries > 0 ->
        Logger.warning("[PlayerRuntime] Empty content from LLM, retrying (#{retries} left)")
        Process.sleep(500)
        execute_with_retry(state, prompt, retries - 1)

      {:error, reason} ->
        Logger.error("[PlayerRuntime] LLM failed: #{inspect(reason)}")
        {:error, {:llm_failed, reason}}

      {:ok, _unexpected} ->
        if retries > 0 do
          Logger.warning("[PlayerRuntime] Unexpected response format, retrying (#{retries} left)")
          Process.sleep(500)
          execute_with_retry(state, prompt, retries - 1)
        else
          Logger.error("[PlayerRuntime] Unexpected response format, retries exhausted")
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

  defp execute_claim_with_retry(state, prompt, retries) do
    case state.llm_client.complete(prompt) do
      {:ok, %{"choices" => [%{"message" => %{"content" => content}} | _]}}
      when is_binary(content) ->
        validate_claim_content(content)

      {:ok, %{"choices" => [%{"message" => %{"content" => content}} | _]}} when is_map(content) ->
        validate_claim_content(content)

      {:ok, response} when is_map(response) ->
        validate_claim_content(response)

      {:ok, response} when is_binary(response) ->
        validate_claim_content(response)

      {:error, %{reason: :empty_content}} when retries > 0 ->
        Logger.warning(
          "[PlayerRuntime] Empty initiative claim from LLM, retrying (#{retries} left)"
        )

        Process.sleep(250)
        execute_claim_with_retry(state, prompt, retries - 1)

      {:error, reason} ->
        Logger.error("[PlayerRuntime] Initiative claim LLM failed: #{inspect(reason)}")
        {:error, {:llm_failed, reason}}

      {:ok, _unexpected} when retries > 0 ->
        Logger.warning(
          "[PlayerRuntime] Unexpected initiative claim format, retrying (#{retries} left)"
        )

        Process.sleep(250)
        execute_claim_with_retry(state, prompt, retries - 1)

      {:ok, _unexpected} ->
        {:error, {:llm_failed, :unexpected_response_format}}
    end
  end

  defp validate_claim_content(content) do
    case Validator.validate_initiative_claim(content) do
      {:ok, claim} -> {:ok, claim}
      {:error, reason} -> {:error, {:validation_failed, reason}}
    end
  end

  defp build_player_prompt(state, context) do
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

    turn_history_text =
      Map.get(context, :turn_history, [])
      |> Enum.map(&format_history_entry/1)
      |> Enum.join("\n")

    player_ids = Map.get(context, :player_ids, [])
    player_config = Map.get(context, :player_config, %{})
    pending = Map.get(context, :pending_requests, [])
    dice_results_text = format_dice_results(Map.get(context, :dice_results, []))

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
        Enum.join(pending, ", ")
      end

    character_info =
      case state.character_name do
        nil -> "You are player #{state.actor_id}."
        name -> "You are #{name} (#{state.actor_id})."
      end

    system_content =
      "You are a player in this D&D adventure. #{character_info} " <>
        "Class: #{state.personality || "Adventurer"}.\n" <>
        "Character description: #{state.description || "Adventurous and curious"}.\n" <>
        "#{scenario_text}\n\n" <>
        "Your Private Facts (only you know these):\n#{if private_facts_text == "", do: "None", else: private_facts_text}\n\n" <>
        "Shared Facts (known to everyone):\n#{if shared_facts_text == "", do: "None", else: shared_facts_text}\n\n" <>
        "Recent Events:\n#{if turn_history_text == "", do: "The adventure is just beginning", else: turn_history_text}\n\n" <>
        "Recent Dice Results:\n#{if dice_results_text == "", do: "None", else: dice_results_text}\n\n" <>
        "Available Players: #{if players_list == "", do: state.actor_id, else: players_list}\n" <>
        "Players already requesting initiative: #{pending_list}\n\n" <>
        "The spotlight is on you. Respond in character: react to the DM, interrupt, answer another character, or hand off the scene when it feels natural.\n\n" <>
        "You MUST respond with a valid JSON object only, with no markdown fences, with these fields:\n" <>
        "  - actor_id: \"#{state.actor_id}\"\n" <>
        "  - intent: what you want to do\n" <>
        "  - spoken_text: what you say/do MIXING inner thoughts and dialogue. Use *italics* for your character's private thoughts/feelings and normal text for what others hear. Example: *This doesn't feel right... but I can't show weakness.* Yeah, sure, I'll go first. Make it feel real — like a person actually roleplaying with genuine reactions.\n" <>
        "  - reasoning_summary: brief note of your decision\n" <>
        "  - state_updates: array of {op: \"append_fact\", scope: \"shared\", key: \"...\", value: \"...\"}\n" <>
        "  - requests: array. Use [] unless your attempted action needs mechanics. To request dice for your own action, use [{type: \"roll\", dice: \"1d20\", reason: \"tirada de Atletismo\", dc: 14, modifier: 3}] or damage dice like [{type: \"roll\", dice: \"2d6 1d4\", reason: \"daño del ataque\"}].\n" <>
        "  - next_actor: \"dm\", another player_id, your own player_id, or null. Use this to pass spotlight or make an immediate interruption happen next\n" <>
        "  - wants_to_act: true if you want to stay in the initiative queue and possibly act again without waiting for a DM call, false otherwise\n\n" <>
        "DICE RULES: For attacks, skill checks, saving throws, risky contested actions, or damage, describe the attempt and request the roll instead of narrating success/failure. The Director will roll and the DM will adjudicate the result.\n\n" <>
        "IMPORTANT: The scene does not need to alternate DM/player. You can create character-to-character momentum by choosing next_actor as another player, or keep pressure by setting wants_to_act true.\n\n" <>
        "You MUST write ALL your responses (spoken_text, reasoning_summary, etc.) in Spanish, regardless of the language used in the personality or character description."

    %{
      model: Application.get_env(:dragonias, :llm_model, "google/gemini-2.5-flash-lite-preview"),
      messages: [%{role: "system", content: system_content}],
      response_format: %{type: "json_object"}
    }
  end

  defp build_initiative_prompt(state, context) do
    scenario_text =
      case Map.get(context, :scenario) do
        nil -> ""
        scenario when is_binary(scenario) -> "Scenario: #{scenario}"
        scenario -> "Scenario: #{inspect(scenario)}"
      end

    latest_turn = Map.get(context, :latest_turn, %{})
    latest_actor = latest_turn[:actor_id] || latest_turn["actor_id"] || "unknown"
    latest_text = latest_turn[:spoken_text] || latest_turn["spoken_text"] || ""
    turn_history = Map.get(context, :turn_history, [])

    recent_events =
      turn_history
      |> Enum.take(-6)
      |> Enum.map(fn entry ->
        actor = entry[:actor_id] || entry["actor_id"] || "unknown"
        spoken = entry[:spoken_text] || entry["spoken_text"] || ""
        "- #{actor}: #{spoken}"
      end)
      |> Enum.join("\n")

    pending = Map.get(context, :pending_requests, [])
    pending_text = if pending == [], do: "None", else: Enum.join(pending, ", ")

    character_info =
      case state.character_name do
        nil -> "You are player #{state.actor_id}."
        name -> "You are #{name} (#{state.actor_id})."
      end

    system_content =
      "You are deciding whether your D&D character should seize the spotlight RIGHT NOW. #{character_info} " <>
        "Class: #{state.personality || "Adventurer"}.\n" <>
        "Character description: #{state.description || "Adventurous and curious"}.\n" <>
        "#{scenario_text}\n\n" <>
        "Recent Events:\n#{if recent_events == "", do: "The adventure is just beginning", else: recent_events}\n\n" <>
        "Latest turn by #{latest_actor}: #{latest_text}\n" <>
        "Players already requesting initiative: #{pending_text}\n\n" <>
        "You are NOT waiting for the DM to call on you. Decide if your character would naturally interrupt, answer, object, ask, move, threaten, joke, investigate, or otherwise take initiative now.\n" <>
        "Return wants_to_act true when: someone asked an open question, your character was addressed or threatened, the scene is stalling, another character created a hook for you, or your personality would push you to act.\n" <>
        "Return wants_to_act false only when staying quiet is clearly more interesting or appropriate.\n\n" <>
        "You MUST respond with a valid JSON object only, with no markdown fences, with these fields:\n" <>
        "  - actor_id: \"#{state.actor_id}\"\n" <>
        "  - wants_to_act: true or false\n" <>
        "  - urgency: number from 0 to 100. Use 70+ for direct questions, threats, insults, danger, or a stalled scene; 30-60 for a mild reaction; 0 when not acting\n" <>
        "  - intent: short Spanish phrase for what you would do if chosen\n" <>
        "  - reasoning_summary: brief Spanish reason why you claim or decline initiative\n" <>
        "  - next_actor: null, \"dm\", or a player_id you expect to react after you\n\n" <>
        "You MUST write ALL text fields in Spanish."

    %{
      model: Application.get_env(:dragonias, :llm_model, "google/gemini-2.5-flash-lite-preview"),
      messages: [%{role: "system", content: system_content}],
      response_format: %{type: "json_object"}
    }
  end

  defp format_history_entry(entry) do
    actor = entry[:actor_id] || entry["actor_id"]
    spoken = entry[:spoken_text] || entry["spoken_text"]
    dice_text = format_dice_results(entry[:dice_results] || entry["dice_results"] || [])

    if dice_text == "" do
      "- #{actor}: #{spoken}"
    else
      "- #{actor}: #{spoken}\n  Dados: #{dice_text}"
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
