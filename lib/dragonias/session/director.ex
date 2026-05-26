defmodule Dragonias.Session.Director do
  @moduledoc """
  Session GenServer that owns the phase machine, routes turns to runtimes,
  and orchestrates the dynamic game loop.

  The Director MUST NOT decide fiction or narrative outcomes. It is purely
  a workflow orchestrator that mediates between runtimes and the state store.

  ## Turn Model

  The Director resolves spotlight after every turn without deciding fiction:

    1. Any actor may set `next_actor` for an immediate handoff/interruption
    2. DM `target_actor` is still accepted as a legacy handoff
    3. Players can signal `wants_to_act: true` to enter the initiative queue
    4. If no one claims initiative, players are actively polled for spotlight
    5. If the DM monologues for too long, the Director forces player spotlight

  ## Phases

    * `:setup`  — initial state, no runtimes started
    * `:active` — game loop running, actors can dynamically claim turns
  """

  use GenServer

  alias Dragonias.Session.State
  alias Dragonias.Session.Dice
  alias Dragonias.Session.Runtime.PlayerRuntime
  alias Dragonias.Session.RuntimeSupervisor
  alias Dragonias.LLM.Contracts.ActionEnvelope
  alias Dragonias.LLM.Contracts.InitiativeClaim

  defstruct [
    :session_id,
    :dm_id,
    :player_ids,
    :seed,
    :llm_client,
    :personality,
    :scenario,
    :player_config,
    :human_player_id,
    :phase,
    :state,
    :supervisor_pid,
    :current_turn,
    :pending_requests,
    :human_input_queue,
    :awaiting_human_input,
    :waiting_render_event_id,
    :waiting_render_timeout_ms,
    :render_timeout_ref,
    :prefetch_timer_ref,
    :prefetch_task,
    :prefetched_turn_result,
    loop_active: false,
    loop_delay: 0,
    turn_history: [],
    round_number: 0
  ]

  @type turn :: :dm | {:player, String.t()}

  # --- Client API ---

  def start_link(opts) do
    {name, init_opts} = Keyword.pop(opts, :name)
    GenServer.start_link(__MODULE__, init_opts, name: name)
  end

  def phase(pid), do: GenServer.call(pid, :phase)
  def state(pid), do: GenServer.call(pid, :state)
  def start_session(pid), do: GenServer.call(pid, :start_session)
  def current_turn(pid), do: GenServer.call(pid, :current_turn)
  def start_loop(pid), do: GenServer.call(pid, :start_loop)
  def stop_loop(pid), do: GenServer.call(pid, :stop_loop)
  def pause_loop(pid), do: GenServer.call(pid, :pause_loop)
  def loop_active?(pid), do: GenServer.call(pid, :loop_active?)
  def turn_history(pid), do: GenServer.call(pid, :turn_history)
  def supervisor_pid(pid), do: GenServer.call(pid, :supervisor_pid)
  def pending_requests(pid), do: GenServer.call(pid, :pending_requests)
  def round_number(pid), do: GenServer.call(pid, :round_number)
  def human_input_status(pid) when is_pid(pid), do: GenServer.call(pid, :human_input_status)

  def human_input_status(session_id) when is_binary(session_id) do
    case Registry.lookup(Dragonias.Session.Registry, session_id) do
      [{pid, _}] -> GenServer.call(pid, :human_input_status)
      [] -> empty_human_input_status()
    end
  end

  def submit_human_turn(pid, text) when is_pid(pid) do
    GenServer.call(pid, {:submit_human_turn, text})
  end

  def submit_human_turn(session_id, text) when is_binary(session_id) do
    case Registry.lookup(Dragonias.Session.Registry, session_id) do
      [{pid, _}] -> GenServer.call(pid, {:submit_human_turn, text})
      [] -> {:error, %{reason: :session_not_found}}
    end
  end

  def player_summaries(session_id) when is_binary(session_id) do
    case Registry.lookup(Dragonias.Session.Registry, session_id) do
      [{pid, _}] -> GenServer.call(pid, :player_summaries)
      [] -> []
    end
  end

  def session_intro(session_id) when is_binary(session_id) do
    case Registry.lookup(Dragonias.Session.Registry, session_id) do
      [{pid, _}] -> GenServer.call(pid, :session_intro)
      [] -> nil
    end
  end

  def session_events(session_id) when is_binary(session_id) do
    case Registry.lookup(Dragonias.Session.Registry, session_id) do
      [{pid, _}] -> GenServer.call(pid, :session_events)
      [] -> []
    end
  end

  def mark_text_rendered(session_id, event_id) do
    case Registry.lookup(Dragonias.Session.Registry, session_id) do
      [{pid, _}] -> GenServer.cast(pid, {:text_rendered, event_id})
      [] -> :ok
    end
  end

  # --- Server Callbacks ---

  @impl GenServer
  def init(opts) do
    player_ids = Keyword.get(opts, :player_ids, [])
    player_config = Keyword.get(opts, :player_config, %{})

    state = %__MODULE__{
      session_id: Keyword.fetch!(opts, :session_id),
      dm_id: Keyword.fetch!(opts, :dm_id),
      player_ids: player_ids,
      seed: Keyword.fetch!(opts, :seed),
      llm_client: Keyword.fetch!(opts, :llm_client),
      personality: Keyword.get(opts, :personality),
      scenario: Keyword.get(opts, :scenario),
      player_config: player_config,
      human_player_id:
        Keyword.get(opts, :human_player_id) ||
          human_player_id_from_config(player_ids, player_config),
      phase: :setup,
      state: nil,
      supervisor_pid: nil,
      current_turn: :dm,
      pending_requests: [],
      human_input_queue: [],
      awaiting_human_input: nil,
      waiting_render_event_id: nil,
      waiting_render_timeout_ms: nil,
      render_timeout_ref: nil,
      prefetch_timer_ref: nil,
      prefetch_task: nil,
      prefetched_turn_result: nil,
      turn_history: [],
      round_number: 0
    }

    {:ok, state}
  end

  @impl GenServer
  def handle_call(:phase, _from, state) do
    {:reply, state.phase, state}
  end

  @impl GenServer
  def handle_call(:state, _from, state) do
    {:reply, state.state, state}
  end

  @impl GenServer
  def handle_call(:current_turn, _from, state) do
    {:reply, state.current_turn, state}
  end

  @impl GenServer
  def handle_call(:pending_requests, _from, state) do
    {:reply, state.pending_requests, state}
  end

  @impl GenServer
  def handle_call(:human_input_status, _from, state) do
    {:reply, build_human_input_status(state), state}
  end

  @impl GenServer
  def handle_call({:submit_human_turn, text}, _from, state) do
    case normalize_human_input(text) do
      nil ->
        {:reply, {:error, %{reason: :blank_input}}, state}

      normalized_text ->
        submit_human_input(state, normalized_text)
    end
  end

  @impl GenServer
  def handle_call(:round_number, _from, state) do
    {:reply, state.round_number, state}
  end

  @impl GenServer
  def handle_call(:player_summaries, _from, state) do
    {:reply, build_player_summaries(state), state}
  end

  @impl GenServer
  def handle_call(:session_intro, _from, %{phase: :active} = state) do
    {:reply, build_intro_event(state), state}
  end

  def handle_call(:session_intro, _from, state) do
    {:reply, nil, state}
  end

  @impl GenServer
  def handle_call(:session_events, _from, %{phase: :active} = state) do
    {:reply, build_session_events(state), state}
  end

  def handle_call(:session_events, _from, state) do
    {:reply, [], state}
  end

  @impl GenServer
  def handle_call(:start_session, _from, %{phase: :setup} = state) do
    intro_event = build_intro_event(state)

    session_state =
      State.new(
        session_id: state.session_id,
        dm_id: state.dm_id,
        player_ids: state.player_ids
      )
      |> add_intro_fact(intro_event)

    {:ok, sup_pid} =
      start_supervised_runtime(
        session_id: state.session_id,
        dm_id: state.dm_id,
        player_ids: state.player_ids,
        llm_client: state.llm_client,
        personality: state.personality,
        scenario: state.scenario,
        player_config: state.player_config
      )

    publish_event(state.session_id, intro_event)

    new_state = %{state | phase: :active, state: session_state, supervisor_pid: sup_pid}

    new_state = %{
      new_state
      | waiting_render_event_id: intro_event.id,
        waiting_render_timeout_ms: estimate_render_timeout_ms(intro_event.text)
    }

    {:reply, :ok, new_state}
  end

  def handle_call(:start_session, _from, state) do
    {:reply, {:error, %{reason: :invalid_phase}}, state}
  end

  @impl GenServer
  def handle_call(:start_loop, _from, %{phase: :active} = state) do
    if state.loop_active do
      {:reply, {:error, %{reason: :loop_already_active}}, state}
    else
      base_state =
        state
        |> cancel_prefetch()

      new_state =
        base_state
        |> Map.put(:loop_active, true)
        |> Map.put(:current_turn, :dm)
        |> Map.put(:awaiting_human_input, nil)
        |> Map.put(:prefetched_turn_result, nil)
        |> maybe_schedule_display_wait()
        |> maybe_publish_human_input_status()

      schedule_next_turn(new_state)
      {:reply, :ok, new_state}
    end
  end

  def handle_call(:start_loop, _from, state) do
    {:reply, {:error, %{reason: :invalid_phase}}, state}
  end

  @impl GenServer
  def handle_call(:stop_loop, _from, state) do
    new_state =
      state
      |> cancel_render_timeout()
      |> cancel_prefetch()

    {:reply, :ok,
     new_state
     |> Map.put(:loop_active, false)
     |> Map.put(:awaiting_human_input, nil)
     |> Map.put(:prefetched_turn_result, nil)
     |> maybe_publish_human_input_status()}
  end

  @impl GenServer
  def handle_call(:pause_loop, _from, state) do
    new_state =
      state
      |> cancel_render_timeout()
      |> cancel_prefetch()

    {:reply, :ok,
     new_state
     |> Map.put(:loop_active, false)
     |> Map.put(:awaiting_human_input, nil)
     |> Map.put(:prefetched_turn_result, nil)
     |> maybe_publish_human_input_status()}
  end

  @impl GenServer
  def handle_call(:loop_active?, _from, state) do
    {:reply, state.loop_active, state}
  end

  @impl GenServer
  def handle_call(:turn_history, _from, state) do
    {:reply, state.turn_history, state}
  end

  @impl GenServer
  def handle_call(:supervisor_pid, _from, state) do
    {:reply, state.supervisor_pid, state}
  end

  @impl GenServer
  def handle_cast({:text_rendered, event_id}, %{waiting_render_event_id: event_id} = state) do
    new_state =
      %{
        cancel_render_timeout(state)
        | waiting_render_event_id: nil,
          waiting_render_timeout_ms: nil
      }
      |> maybe_publish_prefetched_turn()
      |> maybe_schedule_display_wait()

    if new_state.loop_active and is_nil(new_state.waiting_render_event_id) and
         is_nil(Map.get(new_state, :prefetch_task)) do
      schedule_next_turn(new_state)
    end

    {:noreply, new_state}
  end

  def handle_cast({:text_rendered, _event_id}, state) do
    {:noreply, state}
  end

  # --- handle_info: game loop ---

  @impl GenServer
  def handle_info(:run_turn, %{loop_active: false} = state) do
    {:noreply, state}
  end

  def handle_info(:run_turn, %{awaiting_human_input: player_id} = state)
      when is_binary(player_id) do
    {:noreply, state}
  end

  def handle_info(:run_turn, %{waiting_render_event_id: event_id} = state)
      when is_binary(event_id) do
    {:noreply, state}
  end

  def handle_info(:run_turn, state) do
    {_result, new_state} = attempt_turn(state)
    {:noreply, maybe_schedule_display_wait(new_state)}
  end

  def handle_info({:render_timeout, event_id}, %{waiting_render_event_id: event_id} = state) do
    new_state =
      %{
        state
        | waiting_render_event_id: nil,
          waiting_render_timeout_ms: nil,
          render_timeout_ref: nil
      }
      |> maybe_publish_prefetched_turn()
      |> maybe_schedule_display_wait()

    if new_state.loop_active and is_nil(new_state.waiting_render_event_id) and
         is_nil(Map.get(new_state, :prefetch_task)) do
      schedule_next_turn(new_state)
    end

    {:noreply, new_state}
  end

  def handle_info({:render_timeout, _event_id}, state) do
    {:noreply, state}
  end

  def handle_info(:prefetch_turn, %{loop_active: true, waiting_render_event_id: event_id} = state)
      when is_binary(event_id) do
    task =
      Task.Supervisor.async_nolink(Dragonias.TaskSupervisor, fn ->
        attempt_turn_result(state)
      end)

    {:noreply, state |> Map.put(:prefetch_timer_ref, nil) |> Map.put(:prefetch_task, task)}
  end

  def handle_info(:prefetch_turn, state) do
    {:noreply, Map.put(state, :prefetch_timer_ref, nil)}
  end

  def handle_info({ref, result}, %{prefetch_task: %{ref: ref}} = state) do
    Process.demonitor(ref, [:flush])

    new_state =
      state
      |> Map.put(:prefetch_task, nil)
      |> Map.put(:prefetched_turn_result, result)
      |> maybe_publish_prefetched_turn()

    {:noreply, maybe_schedule_display_wait(new_state)}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, %{prefetch_task: %{ref: ref}} = state) do
    new_state = Map.put(state, :prefetch_task, nil)

    if new_state.loop_active and is_nil(new_state.waiting_render_event_id) do
      schedule_next_turn(new_state)
    end

    {:noreply, new_state}
  end

  def handle_info({:publish_pending_event, session_id, event}, state) do
    publish_event(session_id, event)
    {:noreply, state}
  end

  # --- Private Helpers ---

  defp schedule_next_turn(state) do
    Process.send_after(self(), :run_turn, state.loop_delay)
  end

  defp maybe_schedule_render_timeout(%{waiting_render_event_id: event_id} = state)
       when is_binary(event_id) do
    if is_nil(state.render_timeout_ref) do
      timeout_ms = state.waiting_render_timeout_ms || estimate_render_timeout_ms(nil)

      ref = Process.send_after(self(), {:render_timeout, event_id}, timeout_ms)
      %{state | render_timeout_ref: ref}
    else
      state
    end
  end

  defp maybe_schedule_render_timeout(state), do: state

  defp maybe_schedule_prefetch(%{waiting_render_event_id: event_id} = state)
       when is_binary(event_id) do
    if state.loop_active and is_nil(Map.get(state, :prefetch_timer_ref)) and
         is_nil(Map.get(state, :prefetch_task)) and
         is_nil(Map.get(state, :prefetched_turn_result)) and
         is_nil(Map.get(state, :awaiting_human_input)) and
         not current_human_turn?(state) do
      timeout_ms = state.waiting_render_timeout_ms || estimate_render_timeout_ms(nil)
      prefetch_ms = Application.get_env(:dragonias, :spectator_prefetch_window_ms, 7_000)
      delay_ms = max(timeout_ms - prefetch_ms, 0)
      ref = Process.send_after(self(), :prefetch_turn, delay_ms)
      Map.put(state, :prefetch_timer_ref, ref)
    else
      state
    end
  end

  defp maybe_schedule_prefetch(state), do: state

  defp maybe_schedule_display_wait(state) do
    state
    |> maybe_schedule_render_timeout()
    |> maybe_schedule_prefetch()
  end

  defp cancel_render_timeout(%{render_timeout_ref: ref} = state) when is_reference(ref) do
    Process.cancel_timer(ref)
    %{state | render_timeout_ref: nil}
  end

  defp cancel_render_timeout(state), do: state

  defp cancel_prefetch(state) do
    ref = Map.get(state, :prefetch_timer_ref)
    task = Map.get(state, :prefetch_task)

    if is_reference(ref), do: Process.cancel_timer(ref)
    if match?(%Task{}, task), do: Task.shutdown(task, :brutal_kill)

    state
    |> Map.put(:prefetch_timer_ref, nil)
    |> Map.put(:prefetch_task, nil)
  end

  defp submit_human_input(%{phase: phase} = state, _text) when phase != :active do
    {:reply, {:error, %{reason: :invalid_phase}}, state}
  end

  defp submit_human_input(%{human_player_id: nil} = state, _text) do
    {:reply, {:error, %{reason: :human_player_not_configured}}, state}
  end

  defp submit_human_input(state, text) do
    player_id = state.human_player_id

    cond do
      state.awaiting_human_input == player_id and state.current_turn == {:player, player_id} and
          is_nil(state.waiting_render_event_id) ->
        new_state =
          state
          |> apply_human_input_turn(player_id, text)
          |> maybe_schedule_display_wait()

        {:reply, {:ok, build_human_input_status(new_state)}, new_state}

      true ->
        new_state =
          state
          |> enqueue_human_input(player_id, text)
          |> maybe_publish_human_input_status()
          |> maybe_schedule_human_turn()

        {:reply, {:ok, build_human_input_status(new_state)}, new_state}
    end
  end

  defp normalize_human_input(text) when is_binary(text) do
    text = String.trim(text)
    if text == "", do: nil, else: text
  end

  defp normalize_human_input(_text), do: nil

  defp enqueue_human_input(state, player_id, text) do
    input = %{
      id: "human-input-#{:erlang.unique_integer([:positive])}",
      player_id: player_id,
      text: text
    }

    %{
      state
      | human_input_queue: state.human_input_queue ++ [input],
        pending_requests: add_pending_actor(state.pending_requests, player_id, state)
    }
  end

  defp maybe_schedule_human_turn(
         %{
           loop_active: true,
           current_turn: {:player, player_id},
           waiting_render_event_id: nil,
           awaiting_human_input: nil
         } = state
       ) do
    if human_player?(state, player_id), do: schedule_next_turn(state)
    state
  end

  defp maybe_schedule_human_turn(state), do: state

  defp request_human_input(state, player_id) do
    state
    |> Map.put(:awaiting_human_input, player_id)
    |> maybe_publish_human_input_status()
  end

  defp apply_human_input_turn(state, player_id, text) do
    envelope = human_action_envelope(player_id, text, has_queued_human_input?(state, player_id))

    state
    |> Map.put(:awaiting_human_input, nil)
    |> publish_turn_result({:ok, envelope})
    |> maybe_publish_human_input_status()
  end

  defp human_action_envelope(player_id, text, wants_to_act) do
    %ActionEnvelope{
      actor_id: player_id,
      intent: "input_humano",
      spoken_text: text,
      reasoning_summary: "Acción escrita directamente por el jugador humano.",
      state_updates: [],
      requests: [],
      next_actor: "dm",
      target_actor: nil,
      wants_to_act: wants_to_act
    }
  end

  defp pop_human_input(%{human_input_queue: queue} = state, player_id) do
    case Enum.split_while(queue, &(&1.player_id != player_id)) do
      {before, [input | rest_after]} ->
        {:ok, input, %{state | human_input_queue: before ++ rest_after}}

      {_before, []} ->
        :none
    end
  end

  defp has_queued_human_input?(%{human_input_queue: queue}, player_id) do
    Enum.any?(queue, &(&1.player_id == player_id))
  end

  defp attempt_turn(state) do
    case state.current_turn do
      {:player, player_id} ->
        if human_player?(state, player_id) do
          attempt_human_turn(state, player_id)
        else
          attempt_ai_turn(state)
        end

      _ ->
        attempt_ai_turn(state)
    end
  end

  defp attempt_ai_turn(state) do
    result = attempt_turn_result(state)
    {result_status(result), publish_turn_result(state, result)}
  end

  defp attempt_human_turn(state, player_id) do
    case pop_human_input(state, player_id) do
      {:ok, input, state_without_input} ->
        {:ok, apply_human_input_turn(state_without_input, player_id, input.text)}

      :none ->
        {:waiting_human_input, request_human_input(state, player_id)}
    end
  end

  defp attempt_turn_result(state) do
    case call_runtime(state) do
      {:ok, envelope} ->
        {:ok, envelope}

      {:error, _reason} ->
        case call_runtime(state) do
          {:ok, envelope} ->
            {:ok, envelope}

          {:error, reason} ->
            {:skipped, reason}
        end
    end
  end

  defp result_status({:ok, _envelope}), do: :ok
  defp result_status({:skipped, _reason}), do: :skipped

  defp publish_turn_result(state, {:ok, envelope}), do: apply_turn_success(state, envelope)
  defp publish_turn_result(state, {:skipped, reason}), do: apply_turn_failure(state, reason)

  defp maybe_publish_prefetched_turn(state) do
    result = Map.get(state, :prefetched_turn_result)
    waiting_event_id = Map.get(state, :waiting_render_event_id)

    cond do
      is_nil(result) ->
        state

      is_binary(waiting_event_id) ->
        state

      true ->
        state
        |> Map.put(:prefetched_turn_result, nil)
        |> publish_turn_result(result)
    end
  end

  defp call_runtime(state) do
    runtime_key = runtime_key_for(state.current_turn, state.dm_id)

    case RuntimeSupervisor.runtime_pid(state.supervisor_pid, runtime_key) do
      nil ->
        {:error, :runtime_not_found}

      pid ->
        context = %{
          shared_facts: build_shared_facts(state.state),
          turn_history: state.turn_history,
          actor_role: runtime_key,
          scenario: state.scenario,
          player_ids: state.player_ids,
          player_config: state.player_config,
          pending_requests: state.pending_requests,
          dice_results: recent_dice_results(state.turn_history),
          current_turn: state.current_turn
        }

        runtime_mod = runtime_module_for(runtime_key)
        runtime_mod.take_turn(pid, context)
    end
  end

  defp runtime_key_for(:dm, _dm_id), do: :dm
  defp runtime_key_for({:player, player_id}, _dm_id), do: {:player, player_id}

  defp runtime_module_for(:dm), do: Dragonias.Session.Runtime.DmRuntime
  defp runtime_module_for({:player, _}), do: Dragonias.Session.Runtime.PlayerRuntime

  defp human_player?(%{human_player_id: player_id}, player_id) when is_binary(player_id), do: true
  defp human_player?(_state, _player_id), do: false

  defp current_human_turn?(%{current_turn: {:player, player_id}} = state) do
    human_player?(state, player_id)
  end

  defp current_human_turn?(_state), do: false

  defp human_player_id_from_config(player_ids, player_config) do
    Enum.find(player_ids, fn player_id ->
      player_id
      |> then(&Map.get(player_config, &1, %{}))
      |> human_player_config?()
    end)
  end

  defp human_player_config?(config) do
    controlled_by = Map.get(config, :controlled_by) || Map.get(config, "controlled_by")
    controlled_by in [:human, "human"]
  end

  defp empty_human_input_status do
    %{
      id: "human-input-status",
      type: :human_input_status,
      human_player_id: nil,
      awaiting_player_id: nil,
      queued_count: 0,
      current_turn: nil,
      can_submit: false,
      loop_active: false
    }
  end

  defp build_human_input_status(state) do
    %{
      id: "human-input-status-#{state.session_id}",
      type: :human_input_status,
      human_player_id: state.human_player_id,
      awaiting_player_id: state.awaiting_human_input,
      queued_count: length(state.human_input_queue || []),
      current_turn: state.current_turn,
      can_submit: is_binary(state.human_player_id),
      loop_active: state.loop_active
    }
  end

  defp maybe_publish_human_input_status(%{human_player_id: nil} = state), do: state

  defp maybe_publish_human_input_status(state) do
    publish_event(state.session_id, build_human_input_status(state))
    state
  end

  defp build_shared_facts(nil), do: []
  defp build_shared_facts(state), do: state.shared_facts || []

  defp add_intro_fact(session_state, intro_event) do
    update_in(session_state.shared_facts, &[%{id: intro_event.id, text: intro_event.text} | &1])
  end

  defp recent_dice_results(turn_history) do
    turn_history
    |> Enum.flat_map(fn entry ->
      Map.get(entry, :dice_results) || Map.get(entry, "dice_results") || []
    end)
    |> Enum.take(-6)
  end

  defp request_value(request, key) do
    string_key = to_string(key)

    cond do
      Map.has_key?(request, key) -> Map.get(request, key)
      Map.has_key?(request, string_key) -> Map.get(request, string_key)
      true -> nil
    end
  end

  defp apply_turn_success(state, envelope) do
    new_session_state = State.apply_updates(state.state, envelope.state_updates)
    event_id = render_event_id()
    dice_results = resolve_dice_requests(state, envelope)

    turn_entry = %{
      id: event_id,
      actor_id: envelope.actor_id,
      intent: envelope.intent,
      spoken_text: envelope.spoken_text,
      reasoning_summary: envelope.reasoning_summary,
      dice_results: dice_results
    }

    actor_name = resolve_actor_name(state, envelope.actor_id)
    actor_role = resolve_actor_role(state, envelope.actor_id)

    turn_event = %{
      id: event_id,
      type: :turn_completed,
      actor_id: envelope.actor_id,
      actor_name: actor_name,
      actor_role: actor_role,
      intent: envelope.intent,
      spoken_text: envelope.spoken_text,
      reasoning_summary: envelope.reasoning_summary,
      dice_results: dice_results
    }

    delay_ms = dispatch_turn_with_dice(state, envelope, dice_results, turn_event)

    # Clear pending request if this player just acted
    new_pending =
      case state.current_turn do
        {:player, pid} -> remove_pending_actor(state.pending_requests, pid)
        _ -> state.pending_requests
      end

    # Add player to pending if they want to act
    new_pending =
      if envelope.wants_to_act == true do
        add_pending_actor(new_pending, envelope.actor_id, state)
      else
        new_pending
      end

    # Determine next turn
    {next_turn, new_round, new_pending} =
      resolve_next_turn(state, envelope, new_pending, dice_results)

    %{
      state
      | state: new_session_state,
        turn_history: state.turn_history ++ [turn_entry],
        current_turn: next_turn,
        pending_requests: new_pending,
        waiting_render_event_id: event_id,
        waiting_render_timeout_ms: estimate_render_timeout_ms(envelope.spoken_text) + delay_ms,
        round_number: new_round
    }
  end

  defp dispatch_turn_with_dice(state, _envelope, [], turn_event) do
    publish_event(state.session_id, turn_event)
    0
  end

  defp dispatch_turn_with_dice(state, envelope, dice_results, turn_event) do
    publish_dice_results(state, envelope, dice_results)

    delay_ms = dice_modal_delay_ms()

    if delay_ms > 0 do
      Process.send_after(
        self(),
        {:publish_pending_event, state.session_id, turn_event},
        delay_ms
      )
    else
      publish_event(state.session_id, turn_event)
    end

    delay_ms
  end

  defp dice_modal_delay_ms do
    Application.get_env(:dragonias, :dice_modal_delay_ms, 3500)
  end

  defp resolve_dice_requests(state, envelope) do
    envelope.requests
    |> Enum.with_index(1)
    |> Enum.flat_map(fn {request, index} ->
      salt = dice_salt(state, request, index)

      with {:ok, roller_actor_id} <- resolve_roll_actor(state, envelope, request),
           {:ok, result} <- Dice.roll_request(request, state.seed, roller_actor_id, salt) do
        request_id = result.request_id || dice_request_id(state, index)

        [
          result
          |> Map.put(:request_id, request_id)
          |> Map.put(:event_id, dice_event_id(request_id))
          |> Map.put(:actor_name, resolve_actor_name(state, result.actor_id))
          |> Map.put(:actor_role, resolve_actor_role(state, result.actor_id))
          |> then(&Map.put(&1, :summary, Dice.format_result(&1)))
        ]
      else
        _ -> []
      end
    end)
  end

  defp resolve_roll_actor(state, envelope, request) do
    cond do
      envelope.actor_id in state.player_ids ->
        {:ok, envelope.actor_id}

      envelope.actor_id in ["dm", state.dm_id] ->
        [
          request_value(request, :roller_actor_id),
          request_value(request, :target_actor),
          Map.get(envelope, :target_actor),
          Map.get(envelope, :next_actor)
        ]
        |> Enum.find_value(:error, fn actor_id ->
          case normalize_next_turn(actor_id, state) do
            {:ok, {:player, player_id}} -> concrete_previous_actor_roll(state, player_id)
            _ -> false
          end
        end)

      true ->
        :error
    end
  end

  defp concrete_previous_actor_roll(state, player_id) do
    case List.last(state.turn_history) do
      %{actor_id: ^player_id} -> {:ok, player_id}
      %{"actor_id" => ^player_id} -> {:ok, player_id}
      _ -> false
    end
  end

  defp publish_dice_results(_state, _envelope, []), do: :ok

  defp publish_dice_results(state, _envelope, dice_results) do
    Enum.each(dice_results, fn result ->
      actor_name = result[:actor_name] || resolve_actor_name(state, result.actor_id)
      actor_role = result[:actor_role] || resolve_actor_role(state, result.actor_id)

      publish_event(state.session_id, %{
        id: result.event_id,
        type: :dice_rolled,
        actor_id: result.actor_id,
        actor_name: actor_name,
        actor_role: actor_role,
        request_id: result.request_id,
        reason: result.reason,
        dice: result.expression,
        rolls: result.rolls,
        modifier: result.modifier,
        request_modifier: result.request_modifier,
        total: result.total,
        dc: result.dc,
        outcome: result.outcome,
        summary: result[:summary] || Dice.format_result(result)
      })
    end)
  end

  defp dice_salt(state, request, index) do
    [
      state.session_id,
      length(state.turn_history),
      index,
      request_value(request, :dice),
      request_value(request, :reason),
      request_value(request, :roller_actor_id),
      request_value(request, :target_actor)
    ]
    |> Enum.map(&inspect/1)
    |> Enum.join(":")
  end

  defp dice_request_id(state, index) do
    "roll-#{length(state.turn_history) + 1}-#{index}"
  end

  defp dice_event_id(request_id), do: "dice-#{request_id}"

  defp resolve_next_turn(state, _envelope, pending, [_ | _dice_results]) do
    {:dm, round_after_next_turn(state, :dm), pending}
  end

  defp resolve_next_turn(state, envelope, pending, []) do
    case explicit_next_turn(state, envelope) do
      {:ok, next_turn} ->
        {next_turn, round_after_next_turn(state, next_turn),
         remove_pending_turn(pending, next_turn)}

      :none ->
        case pop_pending_turn(pending) do
          {{:player, _player_id} = next_turn, new_pending} ->
            {next_turn, state.round_number, new_pending}

          :none ->
            case adjudicated_roll_player(state) do
              {:ok, player_id} ->
                {{:player, player_id}, state.round_number,
                 remove_pending_actor(pending, player_id)}

              :none ->
                poll_initiative_or_default(state, envelope, pending)
            end
        end
    end
  end

  defp adjudicated_roll_player(%{current_turn: :dm, turn_history: turn_history} = state) do
    with %{dice_results: [_ | _] = dice_results} <- List.last(turn_history),
         player_id when is_binary(player_id) <- List.first(dice_results)[:actor_id],
         true <- player_id in state.player_ids do
      {:ok, player_id}
    else
      _ -> :none
    end
  end

  defp adjudicated_roll_player(_state), do: :none

  defp apply_turn_failure(state, reason) do
    actor_label = turn_label(state.current_turn, state.dm_id)
    text = "Failed: #{inspect(reason)}"
    event_id = render_event_id()

    publish_event(state.session_id, %{
      id: event_id,
      type: :turn_failed,
      actor_id: actor_label,
      reason: reason
    })

    # On failure, advance to next turn
    {next_turn, new_round, new_pending} =
      case pop_pending_turn(remove_pending_turn(state.pending_requests, state.current_turn)) do
        {{:player, _player_id} = next_turn, new_pending} ->
          {next_turn, state.round_number, new_pending}

        :none ->
          default_next_turn(state, [])
      end

    %{
      state
      | current_turn: next_turn,
        pending_requests: new_pending,
        waiting_render_event_id: event_id,
        waiting_render_timeout_ms: estimate_render_timeout_ms(text),
        round_number: new_round
    }
  end

  defp render_event_id do
    "turn-#{:erlang.unique_integer([:positive])}"
  end

  defp estimate_render_timeout_ms(text) when is_binary(text) do
    configured_timeout = Application.get_env(:dragonias, :spectator_render_fallback_ms)
    graphemes = text |> String.graphemes() |> length()

    configured_timeout || min(45_000, max(1_500, graphemes * 12 + 1_500))
  end

  defp estimate_render_timeout_ms(_) do
    Application.get_env(:dragonias, :spectator_render_fallback_ms) || 2_500
  end

  defp turn_label(:dm, _), do: "dm"
  defp turn_label({:player, pid}, _), do: pid

  defp explicit_next_turn(state, envelope) do
    [Map.get(envelope, :next_actor), Map.get(envelope, :target_actor)]
    |> Enum.find_value(:none, fn actor_id ->
      case normalize_next_turn(actor_id, state) do
        {:ok, next_turn} -> {:ok, next_turn}
        :error -> false
      end
    end)
  end

  defp normalize_next_turn(actor_id, state) when is_binary(actor_id) do
    actor_id = String.trim(actor_id)

    cond do
      actor_id in ["dm", state.dm_id] -> {:ok, :dm}
      actor_id in state.player_ids -> {:ok, {:player, actor_id}}
      true -> :error
    end
  end

  defp normalize_next_turn(_actor_id, _state), do: :error

  defp default_next_turn(%{current_turn: :dm, round_number: round_number}, _pending) do
    {:dm, round_number + 1, []}
  end

  defp default_next_turn(state, pending) do
    {:dm, state.round_number, pending}
  end

  defp round_after_next_turn(%{current_turn: :dm, round_number: round_number}, :dm) do
    round_number + 1
  end

  defp round_after_next_turn(state, _next_turn), do: state.round_number

  defp add_pending_actor(pending, actor_id, state) do
    cond do
      actor_id not in state.player_ids -> pending
      actor_id in pending -> pending
      true -> pending ++ [actor_id]
    end
  end

  defp remove_pending_turn(pending, {:player, player_id}),
    do: remove_pending_actor(pending, player_id)

  defp remove_pending_turn(pending, :dm), do: pending

  defp remove_pending_actor(pending, player_id) do
    Enum.reject(pending, &(&1 == player_id))
  end

  defp pop_pending_turn([player_id | rest]), do: {{:player, player_id}, rest}
  defp pop_pending_turn([]), do: :none

  defp poll_initiative_or_default(state, envelope, pending) do
    case collect_initiative_claims(state, envelope, pending) |> select_initiative_claim(state) do
      {:ok, player_id} ->
        {{:player, player_id}, state.round_number, remove_pending_actor(pending, player_id)}

      :none ->
        force_player_or_default(state, envelope, pending)
    end
  end

  defp collect_initiative_claims(state, envelope, pending) do
    excluded_actor = excluded_initiative_actor(state.current_turn)
    context = build_initiative_context(state, envelope, pending)

    state.player_ids
    |> Enum.reject(&(&1 == excluded_actor))
    |> Enum.flat_map(fn player_id ->
      case RuntimeSupervisor.runtime_pid(state.supervisor_pid, {:player, player_id}) do
        nil ->
          []

        pid ->
          case safe_consider_initiative(pid, context) do
            {:ok, %InitiativeClaim{actor_id: ^player_id, wants_to_act: true, urgency: urgency}}
            when urgency > 0 ->
              [{player_id, urgency}]

            _ ->
              []
          end
      end
    end)
  end

  defp excluded_initiative_actor({:player, player_id}), do: player_id
  defp excluded_initiative_actor(:dm), do: nil

  defp build_initiative_context(state, envelope, pending) do
    latest_turn = %{
      actor_id: envelope.actor_id,
      intent: envelope.intent,
      spoken_text: envelope.spoken_text,
      reasoning_summary: envelope.reasoning_summary
    }

    %{
      shared_facts: build_shared_facts(state.state),
      turn_history: state.turn_history ++ [latest_turn],
      actor_role: :initiative_observer,
      scenario: state.scenario,
      player_ids: state.player_ids,
      player_config: state.player_config,
      pending_requests: pending,
      current_turn: state.current_turn,
      latest_turn: latest_turn
    }
  end

  defp safe_consider_initiative(pid, context) do
    try do
      PlayerRuntime.consider_initiative(pid, context)
    catch
      :exit, reason -> {:error, reason}
    end
  end

  defp select_initiative_claim([], _state), do: :none

  defp select_initiative_claim(claims, state) do
    {player_id, _urgency} =
      Enum.max_by(claims, fn {player_id, urgency} ->
        {urgency, initiative_tiebreaker(state, player_id)}
      end)

    {:ok, player_id}
  end

  defp initiative_tiebreaker(state, player_id) do
    :erlang.phash2({state.seed, state.round_number, length(state.turn_history), player_id}, 1_000)
  end

  defp force_player_or_default(%{current_turn: :dm} = state, envelope, pending) do
    max_dm_turns = Application.get_env(:dragonias, :max_consecutive_dm_turns, 2)

    if consecutive_actor_turns(state.turn_history, envelope.actor_id) >= max_dm_turns do
      case next_spotlight_player(state) do
        nil ->
          default_next_turn(state, pending)

        player_id ->
          {{:player, player_id}, state.round_number, remove_pending_actor(pending, player_id)}
      end
    else
      default_next_turn(state, pending)
    end
  end

  defp force_player_or_default(state, _envelope, pending), do: default_next_turn(state, pending)

  defp consecutive_actor_turns(turn_history, actor_id) do
    turn_history
    |> Enum.reverse()
    |> Enum.map(&turn_actor_id/1)
    |> then(&[actor_id | &1])
    |> Enum.take_while(&(&1 == actor_id))
    |> length()
  end

  defp turn_actor_id(entry), do: entry[:actor_id] || entry["actor_id"]

  defp next_spotlight_player(%{player_ids: []}), do: nil

  defp next_spotlight_player(state) do
    recent_actor_ids =
      state.turn_history
      |> Enum.reverse()
      |> Enum.map(&turn_actor_id/1)

    Enum.min_by(state.player_ids, fn player_id ->
      {recent_actor_index(recent_actor_ids, player_id), initiative_tiebreaker(state, player_id)}
    end)
  end

  defp recent_actor_index(recent_actor_ids, player_id) do
    Enum.find_index(recent_actor_ids, &(&1 == player_id)) || -1
  end

  defp start_supervised_runtime(opts) do
    RuntimeSupervisor.start_link(opts)
  end

  defp resolve_actor_name(_state, "dm"), do: "Dungeon Master"

  defp resolve_actor_name(state, player_id) do
    case Map.get(state.player_config, player_id) do
      %{character_name: name} when is_binary(name) -> name
      _ -> player_id
    end
  end

  defp resolve_actor_role(_state, "dm"), do: "DM"

  defp resolve_actor_role(state, player_id) do
    case Map.get(state.player_config, player_id) do
      %{personality: role} when is_binary(role) -> role
      _ -> nil
    end
  end

  defp build_player_summaries(state) do
    Enum.map(state.player_ids, fn player_id ->
      config = Map.get(state.player_config, player_id, %{})

      %{
        id: player_id,
        name: Map.get(config, :character_name) || player_id,
        role: Map.get(config, :personality),
        controlled_by: Map.get(config, :controlled_by) || :ai
      }
    end)
  end

  defp build_session_events(state) do
    [build_intro_event(state) | build_turn_events(state)]
  end

  defp build_turn_events(state) do
    state.turn_history
    |> Enum.with_index(1)
    |> Enum.map(fn {entry, index} -> build_turn_event(state, entry, index) end)
  end

  defp build_turn_event(state, entry, index) do
    actor_id = turn_actor_id(entry)

    %{
      id:
        Map.get(entry, :id) || Map.get(entry, "id") || "session-#{state.session_id}-turn-#{index}",
      type: :turn_completed,
      actor_id: actor_id,
      actor_name: resolve_actor_name(state, actor_id),
      actor_role: resolve_actor_role(state, actor_id),
      intent: Map.get(entry, :intent) || Map.get(entry, "intent"),
      spoken_text: Map.get(entry, :spoken_text) || Map.get(entry, "spoken_text"),
      reasoning_summary:
        Map.get(entry, :reasoning_summary) || Map.get(entry, "reasoning_summary"),
      dice_results: Map.get(entry, :dice_results) || Map.get(entry, "dice_results") || []
    }
  end

  defp build_intro_event(state) do
    %{
      id: intro_event_id(state.session_id),
      type: :session_started,
      session_id: state.session_id,
      actor_id: "system",
      actor_name: "Prólogo",
      actor_role: "Contexto",
      text: build_intro_text(state),
      players: build_player_summaries(state)
    }
  end

  defp intro_event_id(session_id), do: "session-#{session_id}-intro"

  defp build_intro_text(state) do
    premise = scenario_premise(normalize_intro_text(state.scenario))
    players = build_player_summaries(state)

    [
      "Prólogo.",
      premise,
      party_intro_line(players),
      "Cada cual llega con deudas, secretos y motivos suficientes para no dar media vuelta.",
      "En el aire se nota una tensión antigua, como si el mundo contuviera la respiración.",
      "Lo que ocurra a continuación decidirá qué clase de leyenda empieza hoy."
    ]
    |> Enum.join("\n")
  end

  defp scenario_premise("Dungeon Crawl") do
    "Ante una ruina subterránea, los rumores hablan de tesoros olvidados, puertas selladas y peligros que todavía no han mostrado su forma."
  end

  defp scenario_premise("Tavern Encounter") do
    "En una taberna viva y ruidosa, un rumor, una deuda o una amenaza está a punto de romper la calma aparente."
  end

  defp scenario_premise("Dragon's Lair") do
    "En el territorio de un dragón, las señales de fuego antiguo y el silencio tenso prometen un peligro enorme."
  end

  defp scenario_premise(nil) do
    "La aventura está a punto de empezar, y el mundo ya prepara una amenaza que nadie puede ignorar."
  end

  defp scenario_premise(scenario) do
    "La aventura empieza bajo el marco de #{scenario}, con una promesa clara de peligro, misterio y decisiones difíciles."
  end

  defp party_intro_line(players) do
    case format_party(players) do
      "" ->
        "Todavía no hay protagonistas definidos, pero la aventura ya está buscando nombres."

      party ->
        "El destino ha reunido a #{party}; no todos confían entre sí, pero todos tienen algo que perder."
    end
  end

  defp format_party(players) do
    players
    |> Enum.map(fn player ->
      name = normalize_intro_text(player[:name]) || "un personaje sin nombre"

      case normalize_intro_text(player[:role]) do
        nil -> name
        role -> "#{name} (#{role})"
      end
    end)
    |> Enum.join(", ")
  end

  defp normalize_intro_text(value) when is_binary(value) do
    value = String.trim(value)
    if value == "", do: nil, else: value
  end

  defp normalize_intro_text(_value), do: nil

  defp publish_event(session_id, event) do
    Phoenix.PubSub.broadcast(
      Dragonias.pubsub_server(),
      "session:#{session_id}",
      {:session_event, event}
    )
  end
end
