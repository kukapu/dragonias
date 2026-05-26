defmodule Dragonias.LLM.Contracts.ActionEnvelope do
  @moduledoc """
  Typed action envelope consumed by the Director.

  `next_actor` lets any actor hand off spotlight to the DM or a player.
  DM `target_actor` is kept as a legacy handoff field. When a player responds,
  `wants_to_act` signals they want another turn soon.

  `requests` may include dice roll requests such as
  `%{type: "roll", dice: "2d6 1d4", reason: "damage"}`. The Director rolls
  them deterministically and passes the result to the DM for adjudication.
  """

  @enforce_keys [:actor_id, :intent, :spoken_text, :reasoning_summary, :state_updates, :requests]
  defstruct [
    :actor_id,
    :intent,
    :spoken_text,
    :reasoning_summary,
    :state_updates,
    :requests,
    :next_actor,
    :target_actor,
    :wants_to_act
  ]

  @type t :: %__MODULE__{
          actor_id: String.t(),
          intent: String.t(),
          spoken_text: String.t(),
          reasoning_summary: String.t(),
          state_updates: [map()],
          requests: [map()],
          next_actor: String.t() | nil,
          target_actor: String.t() | nil,
          wants_to_act: boolean() | nil
        }
end
