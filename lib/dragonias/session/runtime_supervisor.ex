defmodule Dragonias.Session.RuntimeSupervisor do
  @moduledoc """
  Per-session supervisor that manages DM and player runtimes.

  Started by the Director for each session. Supervises one DmRuntime
  and one PlayerRuntime per player, all under a one-for-one strategy
  so a single runtime crash doesn't cascade.
  """

  use Supervisor

  alias Dragonias.Session.Runtime.DmRuntime
  alias Dragonias.Session.Runtime.PlayerRuntime

  def start_link(opts) do
    Supervisor.start_link(__MODULE__, opts)
  end

  @impl Supervisor
  def init(opts) do
    session_id = Keyword.fetch!(opts, :session_id)
    dm_id = Keyword.fetch!(opts, :dm_id)
    player_ids = Keyword.get(opts, :player_ids, [])
    llm_client = Keyword.get(opts, :llm_client)
    personality = Keyword.get(opts, :personality)
    scenario = Keyword.get(opts, :scenario)
    player_config = Keyword.get(opts, :player_config, %{})

    dm_spec = %{
      id: {:dm_runtime, session_id},
      start:
        {DmRuntime, :start_link,
         [
           [
             session_id: session_id,
             actor_id: dm_id,
             llm_client: llm_client,
             personality: personality,
             scenario: scenario
           ]
         ]},
      restart: :permanent
    }

    player_specs =
      player_ids
      |> Enum.reject(fn player_id ->
        player_id
        |> then(&Map.get(player_config, &1, %{}))
        |> human_player_config?()
      end)
      |> Enum.map(fn player_id ->
        pconfig = Map.get(player_config, player_id, %{})

        %{
          id: {:player_runtime, session_id, player_id},
          start:
            {PlayerRuntime, :start_link,
             [
               [
                 session_id: session_id,
                 actor_id: player_id,
                 llm_client: llm_client,
                 personality: Map.get(pconfig, :personality),
                 scenario: scenario,
                 character_name: Map.get(pconfig, :character_name),
                 description: Map.get(pconfig, :description)
               ]
             ]},
          restart: :permanent
        }
      end)

    Supervisor.init([dm_spec | player_specs], strategy: :one_for_one)
  end

  defp human_player_config?(config) do
    controlled_by = Map.get(config, :controlled_by) || Map.get(config, "controlled_by")
    controlled_by in [:human, "human"]
  end

  @doc """
  Returns the PID of a runtime managed by this supervisor.
  Accepts `:dm` or `{:player, player_id}` as the key.
  """
  def runtime_pid(supervisor_pid, :dm) do
    find_child_by_id(supervisor_pid, fn
      {:dm_runtime, _} -> true
      _ -> false
    end)
  end

  def runtime_pid(supervisor_pid, {:player, player_id}) do
    find_child_by_id(supervisor_pid, fn
      {:player_runtime, _, ^player_id} -> true
      _ -> false
    end)
  end

  defp find_child_by_id(supervisor_pid, id_matcher) do
    Enum.find_value(Supervisor.which_children(supervisor_pid), fn
      {id, pid, :worker, _} when is_pid(pid) -> if id_matcher.(id), do: pid
      _ -> nil
    end)
  end
end
