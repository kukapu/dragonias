defmodule Dragonias.Session.Runtime do
  @moduledoc """
  Common behaviour for DM and player runtime GenServers.

  Each runtime owns its private context and assembles prompts scoped
  to the actor's visibility. The Director invokes runtimes through
  this behaviour seam.
  """

  alias Dragonias.LLM.Contracts.ActionEnvelope
  alias Dragonias.LLM.Contracts.InitiativeClaim

  @type fact :: %{id: String.t(), text: String.t()}
  @type packet :: %{
          session_id: String.t(),
          actor_id: String.t(),
          private_facts: [fact()],
          shared_facts: [fact()]
        }
  @type context :: %{
          shared_facts: [fact()],
          scenario: map(),
          turn_history: [map()],
          dice_results: [map()],
          actor_role: :dm | {:player, String.t()}
        }

  @callback put_private_fact(pid(), fact()) :: :ok
  @callback packet(pid()) :: packet()
  @callback take_turn(pid(), context()) :: {:ok, ActionEnvelope.t()} | {:error, term()}
  @callback consider_initiative(pid(), context()) :: {:ok, InitiativeClaim.t()} | {:error, term()}

  @optional_callbacks [take_turn: 2, consider_initiative: 2]
end
