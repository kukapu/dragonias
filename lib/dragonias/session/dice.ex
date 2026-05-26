defmodule Dragonias.Session.Dice do
  @moduledoc """
  Deterministic dice helpers for session orchestration.

  Dice expressions support one or more terms such as `1d20`, `2d6 1d4`,
  or `1d20+3`. The Director uses the session seed, actor, and turn/request
  salt so repeated runs are deterministic without every roll for an actor being
  identical.
  """

  @allowed_request_phases [:awaiting_action, :awaiting_roll_resolution, :initiative_setup]
  @max_terms 12
  @max_dice_per_term 20
  @max_total_dice 40
  @max_sides 100

  def roll_d20(seed, actor_id) when is_binary(seed) and is_binary(actor_id) do
    source = :erlang.phash2({seed, actor_id}, 1_000_000)
    rem(source, 20) + 1
  end

  def initiative_order(actor_ids, seed) when is_list(actor_ids) and is_binary(seed) do
    actor_ids
    |> Enum.map(fn actor_id -> %{actor_id: actor_id, roll: roll_d20(seed, actor_id)} end)
    |> Enum.sort_by(fn %{actor_id: actor_id, roll: roll} -> {-roll, actor_id} end)
  end

  def parse_expression(expression) when is_binary(expression) do
    tokens = tokenize(expression)

    with [_ | _] <- tokens,
         {:ok, terms, modifier, total_dice} <- parse_tokens(tokens),
         true <- terms != [],
         true <- total_dice <= @max_total_dice do
      {:ok,
       %{
         expression: normalize_expression(terms, modifier),
         terms: terms,
         modifier: modifier
       }}
    else
      [] -> {:error, :empty_expression}
      false -> {:error, :invalid_expression}
      {:error, reason} -> {:error, reason}
    end
  end

  def parse_expression(_expression), do: {:error, :invalid_expression}

  def valid_expression?(expression) do
    match?({:ok, _parsed}, parse_expression(expression))
  end

  def roll(expression, seed, actor_id, salt \\ "")

  def roll(expression, seed, actor_id, salt)
      when is_binary(seed) and is_binary(actor_id) do
    with {:ok, parsed} <- parse_expression(expression) do
      {rolls, dice_total} =
        parsed.terms
        |> Enum.with_index()
        |> Enum.map_reduce(0, fn {term, term_index}, acc ->
          values =
            1..term.count
            |> Enum.map(fn die_index ->
              roll_die(seed, actor_id, salt, term_index, die_index, term.sides)
            end)

          total = Enum.sum(values)

          roll = %{
            term: "#{term.count}d#{term.sides}",
            count: term.count,
            sides: term.sides,
            values: values,
            total: total
          }

          {roll, acc + total}
        end)

      {:ok,
       %{
         expression: parsed.expression,
         rolls: rolls,
         modifier: parsed.modifier,
         total: dice_total + parsed.modifier
       }}
    end
  end

  def roll(_expression, _seed, _actor_id, _salt), do: {:error, :invalid_roll_context}

  def roll_request(request, seed, actor_id, salt \\ "")

  def roll_request(request, seed, actor_id, salt) when is_map(request) do
    type = request |> request_value(:type) |> normalize_request_type()

    expression =
      case type do
        "roll" -> request_value(request, :dice)
        "roll_d20" -> request_value(request, :dice) || "1d20"
        _ -> nil
      end

    with true <- type in ["roll", "roll_d20"],
         {:ok, request_modifier} <- parse_optional_integer(request_value(request, :modifier), 0),
         {:ok, dc} <- parse_optional_integer(request_value(request, :dc), nil),
         {:ok, roll} <- roll(expression, seed, actor_id, salt) do
      total = roll.total + request_modifier

      {:ok,
       roll
       |> Map.merge(%{
         type: :roll,
         actor_id: actor_id,
         request_id: request_value(request, :request_id) || request_value(request, :id),
         reason: request_value(request, :reason),
         action: request_value(request, :action),
         skill: request_value(request, :skill),
         target_id: request_value(request, :target_id),
         request_modifier: request_modifier,
         dc: dc,
         total: total,
         outcome: outcome(total, dc)
       })}
    else
      false -> {:error, :unsupported_request}
      {:error, reason} -> {:error, reason}
    end
  end

  def roll_request(_request, _seed, _actor_id, _salt), do: {:error, :invalid_request}

  def format_result(result) when is_map(result) do
    rolls_text =
      result
      |> Map.get(:rolls, [])
      |> Enum.map_join("; ", fn roll ->
        "#{roll.term}: #{Enum.join(roll.values, ", ")}"
      end)

    modifier_text = signed_part("expr", Map.get(result, :modifier, 0))
    request_modifier_text = signed_part("mod", Map.get(result, :request_modifier, 0))
    dc_text = if result[:dc], do: " vs DC #{result.dc}", else: ""
    outcome_text = if result[:outcome], do: " (#{result.outcome})", else: ""

    "#{result.expression} [#{rolls_text}]#{modifier_text}#{request_modifier_text} = #{result.total}#{dc_text}#{outcome_text}"
  end

  def allowed_request?(phase, request) when is_map(request) do
    type = request |> request_value(:type) |> normalize_request_type()
    phase in @allowed_request_phases and type in ["roll", "roll_d20"]
  end

  def allowed_request?(_phase, _request), do: false

  def allowed_request(phase, request), do: allowed_request?(phase, request)

  defp tokenize(expression) do
    expression
    |> String.downcase()
    |> String.trim()
    |> String.replace(~r/\s*\+\s*/, " ")
    |> String.replace(~r/\s*-\s*/, " -")
    |> String.split(~r/\s+/, trim: true)
  end

  defp parse_tokens(tokens) when length(tokens) > @max_terms do
    {:error, :too_many_terms}
  end

  defp parse_tokens(tokens) do
    tokens
    |> Enum.reduce_while({:ok, [], 0, 0}, fn token, {:ok, terms, modifier, total_dice} ->
      case parse_token(token) do
        {:ok, {:dice, term}} ->
          new_total_dice = total_dice + term.count

          if new_total_dice > @max_total_dice do
            {:halt, {:error, :too_many_dice}}
          else
            {:cont, {:ok, terms ++ [term], modifier, new_total_dice}}
          end

        {:ok, {:modifier, value}} ->
          {:cont, {:ok, terms, modifier + value, total_dice}}

        {:error, reason} ->
          {:halt, {:error, reason}}
      end
    end)
  end

  defp parse_token(token) do
    case Regex.run(~r/^(\d*)d(\d+)$/, token) do
      [_, count_text, sides_text] ->
        count = if count_text == "", do: 1, else: String.to_integer(count_text)
        sides = String.to_integer(sides_text)

        cond do
          count < 1 -> {:error, :invalid_dice_count}
          count > @max_dice_per_term -> {:error, :too_many_dice}
          sides < 2 or sides > @max_sides -> {:error, :invalid_dice_sides}
          true -> {:ok, {:dice, %{count: count, sides: sides}}}
        end

      _ ->
        case Integer.parse(token) do
          {value, ""} -> {:ok, {:modifier, value}}
          _ -> {:error, :invalid_term}
        end
    end
  end

  defp normalize_expression(terms, 0) do
    Enum.map_join(terms, "+", &"#{&1.count}d#{&1.sides}")
  end

  defp normalize_expression(terms, modifier) when modifier > 0 do
    "#{normalize_expression(terms, 0)}+#{modifier}"
  end

  defp normalize_expression(terms, modifier) do
    "#{normalize_expression(terms, 0)}#{modifier}"
  end

  defp roll_die(seed, actor_id, salt, term_index, die_index, sides) do
    source = :erlang.phash2({seed, actor_id, salt, term_index, die_index, sides}, 1_000_000)
    rem(source, sides) + 1
  end

  defp parse_optional_integer(nil, default), do: {:ok, default}
  defp parse_optional_integer(value, _default) when is_integer(value), do: {:ok, value}
  defp parse_optional_integer(value, _default) when is_float(value), do: {:ok, round(value)}
  defp parse_optional_integer(_value, _default), do: {:error, :invalid_number}

  defp outcome(_total, nil), do: nil
  defp outcome(total, dc) when total >= dc, do: :success
  defp outcome(_total, _dc), do: :failure

  defp request_value(request, key) do
    string_key = to_string(key)

    cond do
      Map.has_key?(request, key) -> Map.get(request, key)
      Map.has_key?(request, string_key) -> Map.get(request, string_key)
      true -> nil
    end
  end

  defp normalize_request_type(type) when is_atom(type), do: Atom.to_string(type)
  defp normalize_request_type(type) when is_binary(type), do: type
  defp normalize_request_type(_type), do: nil

  defp signed_part(_label, 0), do: ""
  defp signed_part(label, value) when value > 0, do: " + #{label} #{value}"
  defp signed_part(label, value), do: " - #{label} #{abs(value)}"
end
