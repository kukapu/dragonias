defmodule Dragonias.Session.State do
  @moduledoc """
  Shared and private session state with visibility-aware packet builders.
  """

  defstruct session_id: nil,
            dm_id: nil,
            player_ids: [],
            shared_facts: [],
            dm_private_facts: [],
            player_private_facts: %{}

  @type fact :: %{required(:id) => String.t(), required(:text) => String.t()}
  @type viewer :: :dm | :spectator | {:player, String.t()}
  @type t :: %__MODULE__{
          session_id: String.t() | nil,
          dm_id: String.t() | nil,
          player_ids: [String.t()],
          shared_facts: [fact()],
          dm_private_facts: [fact()],
          player_private_facts: %{optional(String.t()) => [fact()]}
        }

  def new(opts \\ []) do
    player_ids = Keyword.get(opts, :player_ids, [])

    %__MODULE__{
      session_id: Keyword.get(opts, :session_id),
      dm_id: Keyword.get(opts, :dm_id),
      player_ids: player_ids,
      player_private_facts: Map.new(player_ids, &{&1, []})
    }
  end

  def put_private_fact(%__MODULE__{} = state, :dm, fact) when is_map(fact) do
    update_in(state.dm_private_facts, &[normalize_fact(fact) | &1])
  end

  def put_private_fact(%__MODULE__{} = state, {:player, player_id}, fact) when is_map(fact) do
    update_in(state.player_private_facts[player_id], fn facts ->
      [normalize_fact(fact) | List.wrap(facts)]
    end)
  end

  def reveal_fact(%__MODULE__{} = state, :dm, fact_id) when is_binary(fact_id) do
    {revealed, remaining} = extract_fact(state.dm_private_facts, fact_id)

    state
    |> Map.put(:dm_private_facts, remaining)
    |> maybe_put_shared_fact(revealed)
  end

  def reveal_fact(%__MODULE__{} = state, {:player, player_id}, fact_id) when is_binary(fact_id) do
    facts = Map.get(state.player_private_facts, player_id, [])
    {revealed, remaining} = extract_fact(facts, fact_id)

    state
    |> put_in([Access.key(:player_private_facts), player_id], remaining)
    |> maybe_put_shared_fact(revealed)
  end

  def packet_for(%__MODULE__{} = state, :dm) do
    %{
      session_id: state.session_id,
      dm_id: state.dm_id,
      player_ids: state.player_ids,
      shared_facts: Enum.reverse(state.shared_facts),
      dm_private_facts: Enum.reverse(state.dm_private_facts),
      player_private_facts: state.player_private_facts
    }
  end

  def packet_for(%__MODULE__{} = state, {:player, player_id}) do
    %{
      session_id: state.session_id,
      player_id: player_id,
      shared_facts: Enum.reverse(state.shared_facts),
      private_facts: state.player_private_facts |> Map.get(player_id, []) |> Enum.reverse(),
      dm_private_facts: []
    }
  end

  def packet_for(%__MODULE__{} = state, :spectator) do
    %{
      session_id: state.session_id,
      shared_facts: Enum.reverse(state.shared_facts),
      dm_private_facts: []
    }
  end

  defp maybe_put_shared_fact(state, nil), do: state

  defp maybe_put_shared_fact(state, fact) do
    update_in(state.shared_facts, &[fact | &1])
  end

  defp extract_fact(facts, fact_id) do
    {matching, remaining} = Enum.split_with(facts, &(&1.id == fact_id))
    {List.first(matching), remaining}
  end

  defp normalize_fact(fact) do
    %{id: fact.id || fact[:id], text: fact.text || fact[:text]}
  end

  @doc """
  Applies a list of state update operations to the session state.

  Each update is a map with at least `:op`, `:scope`, `:key`, and `:value`.
  Unknown ops and scopes are silently skipped. Returns the updated state.
  """
  def apply_updates(%__MODULE__{} = state, updates) when is_list(updates) do
    Enum.reduce(updates, state, &apply_single_update/2)
  end

  defp apply_single_update(%{op: op, scope: scope, key: key, value: value} = update, state) do
    normalized_op = normalize_atom(op)

    case {normalized_op, normalize_atom(scope)} do
      {:append_fact, :shared} ->
        fact = %{key: key, value: value}
        update_in(state.shared_facts, &[fact | &1])

      {:append_fact, :dm} ->
        fact = %{key: key, value: value}
        update_in(state.dm_private_facts, &[fact | &1])

      {:append_fact, :player} ->
        player_id = Map.get(update, :player_id) || Map.get(update, "player_id")

        if player_id != nil and Map.has_key?(state.player_private_facts, player_id) do
          fact = %{key: key, value: value}

          put_in(state, [Access.key(:player_private_facts), player_id], [
            fact | Map.get(state.player_private_facts, player_id, [])
          ])
        else
          state
        end

      _ ->
        state
    end
  end

  defp apply_single_update(_update, state), do: state

  defp normalize_atom(value) when is_atom(value), do: value

  defp normalize_atom(value) when is_binary(value) do
    try do
      String.to_existing_atom(value)
    rescue
      ArgumentError -> nil
    end
  end

  defp normalize_atom(_), do: nil
end
