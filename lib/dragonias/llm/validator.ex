defmodule Dragonias.LLM.Validator do
  @moduledoc """
  Schema validation and bounded repair for LLM turn responses.

  Validates raw LLM output against the DM/player action envelope schema.
  When validation fails and an LLM client is provided, issues repair prompts
  up to `max_retries` times (default: 2). If repair is exhausted, returns a
  structured failure event.
  """

  alias Dragonias.LLM.Contracts
  alias Dragonias.LLM.Contracts.ActionEnvelope

  @default_max_retries 2

  @doc """
  Validates raw LLM content and optionally repairs invalid envelopes.

  ## Options
    * `:llm_client` — module implementing `Dragonias.LLM.Client` for repair
    * `:max_retries` — maximum repair attempts (default: 2)
  """
  def validate_and_repair(role, raw_content, opts \\ [])

  def validate_and_repair(role, raw_content, opts) when is_binary(raw_content) do
    client = Keyword.get(opts, :llm_client)
    max_retries = Keyword.get(opts, :max_retries, @default_max_retries)

    case parse_and_validate(role, raw_content) do
      {:ok, envelope} ->
        {:ok, envelope}

      {:error, reason, errors} when is_nil(client) ->
        {:error, %{reason: reason, errors: errors}}

      {:error, _reason, errors} ->
        attempt_repair(role, raw_content, errors, client, max_retries, 0)
    end
  end

  def validate_and_repair(role, %{} = parsed_content, opts) do
    case Contracts.validate_turn(role, parsed_content) do
      {:ok, %ActionEnvelope{} = envelope} ->
        {:ok, envelope}

      {:error, errors} ->
        client = Keyword.get(opts, :llm_client)
        max_retries = Keyword.get(opts, :max_retries, @default_max_retries)

        if is_nil(client) do
          {:error, %{reason: :schema_invalid, errors: errors}}
        else
          raw = Jason.encode!(parsed_content)
          attempt_repair(role, raw, errors, client, max_retries, 0)
        end
    end
  end

  @doc """
  Validates a lightweight player initiative claim.

  Initiative claims are intentionally not repaired: an invalid claim is safe to
  ignore, while repairing every off-turn poll would add latency and extra calls.
  """
  def validate_initiative_claim(raw_content) when is_binary(raw_content) do
    case decode_json_object(raw_content) do
      {:ok, parsed} when is_map(parsed) -> Contracts.validate_initiative_claim(parsed)
      {:ok, _not_a_map} -> {:error, ["parsed JSON is not an object"]}
      {:error, _} -> {:error, ["content is not valid JSON"]}
    end
  end

  def validate_initiative_claim(%{} = parsed_content) do
    Contracts.validate_initiative_claim(parsed_content)
  end

  def validate_initiative_claim(_content) do
    {:error, ["payload must be a map"]}
  end

  @doc """
  Builds a repair prompt from the invalid raw content and validation errors.
  """
  def build_repair_prompt(raw_content, errors) do
    """
    Your previous response was invalid. Please fix the following errors and return valid JSON only. Do not wrap the JSON in markdown fences.

    ## Errors
    #{Enum.map_join(errors, "\n", fn e -> "- #{e}" end)}

    ## Your previous response
    ```
    #{raw_content}
    ```

    ## Required JSON schema
    Return a JSON object with these required fields:
    - actor_id (string)
    - intent (string)
    - spoken_text (string)
    - reasoning_summary (string)
    - state_updates (array of objects)
    - requests (array of objects, each with a "type" string field; use {"type":"roll","dice":"1d20","reason":"...","dc":15,"modifier":2} for player dice rolls. DM roll requests must also include "roller_actor_id" or "target_actor".)

    Optional fields:
    - next_actor (string or null) — any actor: "dm" or a player id who should react next
    - target_actor (string or null) — DM legacy field: which player should act next
    - wants_to_act (boolean or null) — Player only: whether you want to act again soon
    """
  end

  defp parse_and_validate(role, raw_content) do
    case decode_json_object(raw_content) do
      {:ok, parsed} when is_map(parsed) ->
        case Contracts.validate_turn(role, parsed) do
          {:ok, %ActionEnvelope{} = envelope} -> {:ok, envelope}
          {:error, errors} -> {:error, :schema_invalid, errors}
        end

      {:ok, _not_a_map} ->
        {:error, :invalid_json, ["parsed JSON is not an object"]}

      {:error, _} ->
        {:error, :invalid_json, ["content is not valid JSON"]}
    end
  end

  defp decode_json_object(raw_content) do
    with {:error, _} <- Jason.decode(raw_content),
         {:error, _} <- decode_fenced_json(raw_content) do
      decode_embedded_json(raw_content)
    end
  end

  defp decode_fenced_json(raw_content) do
    case Regex.run(~r/```(?:json)?\s*(\{.*\})\s*```/s, raw_content) do
      [_, json] -> Jason.decode(json)
      _ -> {:error, :no_fenced_json}
    end
  end

  defp decode_embedded_json(raw_content) do
    case Regex.run(~r/(\{.*\})/s, raw_content) do
      [_, json] -> Jason.decode(json)
      _ -> {:error, :no_embedded_json}
    end
  end

  defp attempt_repair(_role, _original_raw, _errors, _client, max_retries, attempts)
       when attempts >= max_retries do
    {:error, %{reason: :repair_exhausted, attempts: attempts}}
  end

  defp attempt_repair(role, original_raw, errors, client, max_retries, attempts) do
    repair_prompt = build_repair_prompt(original_raw, errors)
    model = Application.get_env(:dragonias, :llm_model, "google/gemini-2.5-flash-lite-preview")

    case client.complete(%{
           model: model,
           messages: [%{role: "user", content: repair_prompt}],
           response_format: %{type: "json_object"}
         }) do
      {:ok, %{"choices" => [%{"message" => %{"content" => repaired_content}} | _]}} ->
        case parse_and_validate(role, repaired_content) do
          {:ok, envelope} ->
            {:ok, envelope}

          {:error, _reason, new_errors} ->
            attempt_repair(role, repaired_content, new_errors, client, max_retries, attempts + 1)
        end

      {:ok, _unexpected} ->
        attempt_repair(
          role,
          original_raw,
          ["unexpected LLM response format"],
          client,
          max_retries,
          attempts + 1
        )

      {:error, _} ->
        attempt_repair(
          role,
          original_raw,
          ["LLM client error during repair"],
          client,
          max_retries,
          attempts + 1
        )
    end
  end
end
