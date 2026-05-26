defmodule Dragonias.LLM.Contracts do
  @moduledoc """
  Embedded schema checks for DM and player action envelopes.
  """

  alias Dragonias.LLM.Contracts.ActionEnvelope
  alias Dragonias.LLM.Contracts.InitiativeClaim
  alias Dragonias.Session.Dice

  @required_fields ~w(actor_id intent spoken_text reasoning_summary state_updates requests)
  @claim_required_fields ~w(actor_id wants_to_act urgency intent reasoning_summary)
  @roles [:dm, :player]

  def validate_turn(role, payload) when role in @roles and is_map(payload) do
    errors =
      []
      |> validate_required_fields(payload)
      |> validate_string(payload, "actor_id")
      |> validate_string(payload, "intent")
      |> validate_string(payload, "spoken_text")
      |> validate_string(payload, "reasoning_summary")
      |> validate_list(payload, "state_updates")
      |> validate_list(payload, "requests")
      |> validate_updates(payload)
      |> validate_requests(role, payload)
      |> validate_optional_string(payload, "next_actor")
      |> validate_optional_string(payload, "target_actor")
      |> validate_optional_bool(payload, "wants_to_act")

    case errors do
      [] ->
        {:ok,
         %ActionEnvelope{
           actor_id: payload["actor_id"],
           intent: payload["intent"],
           spoken_text: payload["spoken_text"],
           reasoning_summary: payload["reasoning_summary"],
           state_updates: Enum.map(payload["state_updates"], &atomize_known_keys/1),
           requests: Enum.map(payload["requests"], &atomize_known_keys/1),
           next_actor: payload["next_actor"],
           target_actor: payload["target_actor"],
           wants_to_act: normalize_bool(payload["wants_to_act"])
         }}

      _ ->
        {:error, Enum.reverse(errors)}
    end
  end

  def validate_turn(role, _payload) when role in @roles do
    {:error, ["payload must be a map"]}
  end

  def validate_turn(_role, _payload) do
    {:error, ["unknown role"]}
  end

  def validate_initiative_claim(payload) when is_map(payload) do
    errors =
      []
      |> validate_claim_required_fields(payload)
      |> validate_string(payload, "actor_id")
      |> validate_bool(payload, "wants_to_act")
      |> validate_number_between(payload, "urgency", 0, 100)
      |> validate_string(payload, "intent")
      |> validate_string(payload, "reasoning_summary")
      |> validate_optional_string(payload, "next_actor")

    case errors do
      [] ->
        {:ok,
         %InitiativeClaim{
           actor_id: payload["actor_id"],
           wants_to_act: payload["wants_to_act"],
           urgency: payload["urgency"] |> round() |> min(100) |> max(0),
           intent: payload["intent"],
           reasoning_summary: payload["reasoning_summary"],
           next_actor: payload["next_actor"]
         }}

      _ ->
        {:error, Enum.reverse(errors)}
    end
  end

  def validate_initiative_claim(_payload) do
    {:error, ["payload must be a map"]}
  end

  defp validate_required_fields(errors, payload) do
    Enum.reduce(@required_fields, errors, fn field, acc ->
      if Map.has_key?(payload, field) do
        acc
      else
        ["#{field} is required" | acc]
      end
    end)
  end

  defp validate_claim_required_fields(errors, payload) do
    Enum.reduce(@claim_required_fields, errors, fn field, acc ->
      if Map.has_key?(payload, field) do
        acc
      else
        ["#{field} is required" | acc]
      end
    end)
  end

  defp validate_string(errors, payload, field) do
    case Map.get(payload, field) do
      value when is_binary(value) -> errors
      nil -> errors
      _ -> ["#{field} must be a string" | errors]
    end
  end

  defp validate_list(errors, payload, field) do
    case Map.get(payload, field) do
      value when is_list(value) -> errors
      nil -> errors
      _ -> ["#{field} must be a list" | errors]
    end
  end

  defp validate_updates(errors, payload) do
    payload
    |> Map.get("state_updates", [])
    |> Enum.reduce(errors, fn update, acc ->
      if is_map(update) do
        acc
      else
        ["state_updates entries must be maps" | acc]
      end
    end)
  end

  defp validate_requests(errors, role, payload) do
    payload
    |> Map.get("requests", [])
    |> Enum.reduce(errors, fn request, acc ->
      cond do
        not is_map(request) ->
          ["requests entries must be maps" | acc]

        not is_binary(request["type"]) ->
          ["requests entries must include a string type" | acc]

        request["type"] == "roll" ->
          validate_roll_request(acc, role, payload, request)

        request["type"] == "roll_d20" ->
          validate_legacy_roll_request(acc, role, payload, request)

        true ->
          acc
      end
    end)
  end

  defp validate_roll_request(errors, role, payload, request) do
    errors
    |> validate_request_dice(request, required?: true)
    |> validate_request_optional_number(request, "dc")
    |> validate_request_optional_number(request, "modifier")
    |> validate_request_optional_string(request, "reason")
    |> validate_request_optional_string(request, "roller_actor_id")
    |> validate_request_optional_string(request, "target_actor")
    |> validate_dm_roll_owner(role, payload, request)
  end

  defp validate_legacy_roll_request(errors, role, payload, request) do
    errors
    |> validate_request_dice(request, required?: false)
    |> validate_request_optional_number(request, "dc")
    |> validate_request_optional_number(request, "modifier")
    |> validate_request_optional_string(request, "reason")
    |> validate_request_optional_string(request, "roller_actor_id")
    |> validate_request_optional_string(request, "target_actor")
    |> validate_dm_roll_owner(role, payload, request)
  end

  defp validate_dm_roll_owner(errors, :dm, payload, request) do
    if request["roller_actor_id"] || request["target_actor"] || payload["target_actor"] ||
         payload["next_actor"] do
      errors
    else
      ["dm roll requests must include roller_actor_id or target_actor" | errors]
    end
  end

  defp validate_dm_roll_owner(errors, _role, _payload, _request), do: errors

  defp validate_request_dice(errors, request, opts) do
    required? = Keyword.fetch!(opts, :required?)

    case Map.get(request, "dice") do
      dice when is_binary(dice) ->
        if Dice.valid_expression?(dice) do
          errors
        else
          ["roll request dice must be a valid dice expression" | errors]
        end

      nil when required? ->
        ["roll request dice is required" | errors]

      nil ->
        errors

      _ ->
        ["roll request dice must be a string" | errors]
    end
  end

  defp validate_request_optional_number(errors, request, field) do
    case Map.get(request, field) do
      nil -> errors
      value when is_number(value) -> errors
      _ -> ["roll request #{field} must be a number" | errors]
    end
  end

  defp validate_request_optional_string(errors, request, field) do
    case Map.get(request, field) do
      nil -> errors
      value when is_binary(value) -> errors
      _ -> ["roll request #{field} must be a string" | errors]
    end
  end

  defp validate_optional_string(errors, payload, field) do
    case Map.get(payload, field) do
      nil -> errors
      value when is_binary(value) -> errors
      _ -> ["#{field} must be a string or null" | errors]
    end
  end

  defp validate_optional_bool(errors, payload, field) do
    case Map.get(payload, field) do
      nil -> errors
      true -> errors
      false -> errors
      _ -> ["#{field} must be a boolean or null" | errors]
    end
  end

  defp validate_bool(errors, payload, field) do
    case Map.get(payload, field) do
      true -> errors
      false -> errors
      nil -> errors
      _ -> ["#{field} must be a boolean" | errors]
    end
  end

  defp validate_number_between(errors, payload, field, min, max) do
    case Map.get(payload, field) do
      value when is_number(value) and value >= min and value <= max -> errors
      nil -> errors
      _ -> ["#{field} must be a number between #{min} and #{max}" | errors]
    end
  end

  defp normalize_bool(true), do: true
  defp normalize_bool(false), do: false
  defp normalize_bool(_), do: nil

  defp atomize_known_keys(map) do
    Enum.reduce(map, %{}, fn {key, value}, acc ->
      Map.put(acc, known_key(key), value)
    end)
  end

  defp known_key(key)
       when key in [
              :scope,
              :op,
              :key,
              :value,
              :type,
              :reason,
              :dice,
              :dc,
              :modifier,
              :action,
              :skill,
              :target_id,
              :target_actor,
              :roller_actor_id,
              :request_id,
              :stakes,
              :id
            ],
       do: key

  defp known_key("scope"), do: :scope
  defp known_key("op"), do: :op
  defp known_key("key"), do: :key
  defp known_key("value"), do: :value
  defp known_key("type"), do: :type
  defp known_key("reason"), do: :reason
  defp known_key("dice"), do: :dice
  defp known_key("dc"), do: :dc
  defp known_key("modifier"), do: :modifier
  defp known_key("action"), do: :action
  defp known_key("skill"), do: :skill
  defp known_key("target_id"), do: :target_id
  defp known_key("target_actor"), do: :target_actor
  defp known_key("roller_actor_id"), do: :roller_actor_id
  defp known_key("request_id"), do: :request_id
  defp known_key("stakes"), do: :stakes
  defp known_key("id"), do: :id
  defp known_key(key), do: key
end
