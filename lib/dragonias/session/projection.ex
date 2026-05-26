defmodule Dragonias.Session.Projection do
  @moduledoc """
  Viewer-safe projection derived from shared session state only.

  The projection NEVER includes DM-private facts, player-private facts,
  or raw invalid payloads. It only exposes facts that have been explicitly
  revealed into the shared state.
  """

  @enforce_keys [:session_id]
  defstruct [:session_id, :phase, :active_actor, events: []]

  @type event :: %{id: String.t(), text: String.t()}
  @type t :: %__MODULE__{
          session_id: String.t(),
          phase: atom() | nil,
          active_actor: String.t() | nil,
          events: [event()]
        }

  @doc """
  Derives a spectator-safe projection from the shared session state.

  Only shared (revealed) facts are included. DM-private and player-private
  facts are structurally excluded because they never enter shared_facts.

  ## Options

    * `:active_actor` — the currently active actor ID
    * `:phase` — the current session phase
  """
  def from_shared_state(%Dragonias.Session.State{} = state, opts)
      when is_map(opts) or is_list(opts) do
    opts = Enum.into(opts, %{})

    %__MODULE__{
      session_id: state.session_id,
      phase: Map.get(opts, :phase),
      active_actor: Map.get(opts, :active_actor),
      events: build_events(state.shared_facts)
    }
  end

  # Shared facts are already reversed in State.packet_for(:spectator),
  # but here we work from the raw struct which has them in prepend order.
  # We reverse to get chronological (insertion) order.
  defp build_events(shared_facts) do
    shared_facts
    |> Enum.reverse()
    |> Enum.map(&normalize_event/1)
  end

  defp normalize_event(fact) do
    %{id: fact.id, text: fact.text}
  end
end
