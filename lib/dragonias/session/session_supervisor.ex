defmodule Dragonias.Session.SessionSupervisor do
  @moduledoc """
  High-level API to start Director sessions under the DynamicSupervisor
  with Registry-based naming.

  The Director is started as a child of `Dragonias.Session.DynamicSupervisor`
  and registered under `Dragonias.Session.Registry` via a `:via` tuple,
  so it can be looked up by `session_id`.
  """

  alias Dragonias.Session.Director

  @doc """
  Starts a Director for the given session under the DynamicSupervisor.

  ## Options

    * `:session_id` — required, unique session identifier
    * `:dm_id` — required, DM actor ID
    * `:player_ids` — list of player IDs (default: [])
    * `:seed` — required, deterministic seed
    * `:llm_client` — required, LLM client module

  Returns `{:ok, pid}` or `{:error, reason}`.
  """
  def start_session(opts) do
    session_id = Keyword.fetch!(opts, :session_id)

    name = {:via, Registry, {Dragonias.Session.Registry, session_id}}
    opts_with_name = Keyword.put(opts, :name, name)

    child_spec = %{
      id: session_id,
      start: {Director, :start_link, [opts_with_name]},
      restart: :temporary
    }

    case DynamicSupervisor.start_child(Dragonias.Session.DynamicSupervisor, child_spec) do
      {:ok, pid} ->
        Director.start_session(pid)
        Director.start_loop(pid)
        {:ok, pid}

      error ->
        error
    end
  end
end
