defmodule Dragonias.LLM.Contracts.InitiativeClaim do
  @moduledoc """
  Lightweight claim used by player runtimes to request spotlight between turns.

  This is intentionally separate from ActionEnvelope: a claim decides who should
  speak next, but does not mutate fiction or public state.
  """

  @enforce_keys [:actor_id, :wants_to_act, :urgency, :intent, :reasoning_summary]
  defstruct [:actor_id, :wants_to_act, :urgency, :intent, :reasoning_summary, :next_actor]

  @type t :: %__MODULE__{
          actor_id: String.t(),
          wants_to_act: boolean(),
          urgency: non_neg_integer(),
          intent: String.t(),
          reasoning_summary: String.t(),
          next_actor: String.t() | nil
        }
end
