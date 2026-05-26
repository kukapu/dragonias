defmodule DragoniasWeb.SpectatorLive do
  @moduledoc """
  Spectator LiveView that subscribes to PubSub session events
  and renders the viewer-safe projection.

  Hidden/private data MUST NOT leak into the rendered output.
  """

  use DragoniasWeb, :live_view

  alias Dragonias.Session.Director
  alias Dragonias.Session.Projection

  @impl true
  def mount(%{"session_id" => session_id}, _session, socket) do
    Phoenix.PubSub.subscribe(Dragonias.pubsub_server(), "session:#{session_id}")

    raw_events = Director.session_events(session_id)

    initial_events =
      raw_events
      |> Enum.map(&event_entry/1)

    initial_dice_history =
      raw_events
      |> Enum.flat_map(fn event -> event[:dice_results] || [] end)
      |> normalize_dice_rolls()

    initial_phase = if initial_events == [], do: :setup, else: :active

    {:ok,
     socket
     |> assign(:session_id, session_id)
     |> assign(:phase, initial_phase)
     |> assign(:players, Director.player_summaries(session_id))
     |> assign(:active_actor, nil)
     |> assign(:human_input_status, Director.human_input_status(session_id))
     |> assign(:human_input_form, to_form(%{"text" => ""}, as: :human_input))
     |> assign(:dice_history, initial_dice_history)
     |> assign(:active_dice_roll, nil)
     |> stream(:events, initial_events)}
  end

  @impl true
  def handle_info({:projection_update, %Projection{} = projection}, socket) do
    {:noreply, assign(socket, :phase, projection.phase)}
  end

  def handle_info({:session_event, %{type: :human_input_status} = event}, socket) do
    active_actor = event[:awaiting_player_id] || socket.assigns.active_actor

    {:noreply,
     socket
     |> assign(:human_input_status, normalize_human_input_status(event))
     |> assign(:active_actor, active_actor)}
  end

  def handle_info({:session_event, %{type: :dice_rolled} = event}, socket) do
    roll = normalize_dice_roll(event)
    dice_history = socket.assigns.dice_history ++ [roll]

    {:noreply,
     socket
     |> assign(:active_actor, event[:actor_id])
     |> assign(:dice_history, dice_history)
     |> assign(:active_dice_roll, roll)}
  end

  def handle_info({:session_event, event}, socket) do
    phase =
      case event[:type] do
        :session_started -> :active
        _ -> socket.assigns.phase
      end

    players = update_players(socket.assigns.players, event)

    {:noreply,
     socket
     |> assign(:phase, phase)
     |> assign(:players, players)
     |> assign(:active_actor, event[:actor_id])
     |> stream_insert(:events, event_entry(event))}
  end

  @impl true
  def handle_event("typewriter_done", %{"event_id" => event_id}, socket) do
    Director.mark_text_rendered(socket.assigns.session_id, event_id)
    {:noreply, socket}
  end

  def handle_event("dice_modal_closed", %{"roll_id" => roll_id}, socket) do
    case socket.assigns.active_dice_roll do
      %{id: ^roll_id} -> {:noreply, assign(socket, :active_dice_roll, nil)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("submit_human_input", %{"human_input" => %{"text" => text}}, socket) do
    case Director.submit_human_turn(socket.assigns.session_id, text) do
      {:ok, status} ->
        {:noreply,
         socket
         |> assign(:human_input_status, normalize_human_input_status(status))
         |> assign(:human_input_form, to_form(%{"text" => ""}, as: :human_input))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, human_input_error(reason))}
    end
  end

  def handle_event("submit_human_input", _params, socket) do
    {:noreply, put_flash(socket, :error, "Escribe una acción antes de enviarla.")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash} container_class="max-w-none" main_class="px-0 py-0">
      <section id={"spectator-#{@session_id}"} class="spectator-shell">
        <div class="spectator-board">
          <details
            id={"dice-history-#{@session_id}"}
            class="dice-panel dice-history-shell"
            phx-hook="DiceHistoryNav"
          >
            <summary
              id="dice-history-toggle"
              class="cursor-pointer list-none rounded-full border border-violet-200 bg-white/95 px-4 py-2 text-xs font-bold uppercase tracking-[0.2em] text-violet-700 shadow-lg shadow-slate-950/10 transition hover:border-violet-300 hover:bg-violet-50 dark:border-violet-700 dark:bg-slate-950/95 dark:text-violet-200 dark:hover:bg-violet-950"
            >
              Dados
              <span class="ml-2 rounded-full bg-violet-100 px-2 py-0.5 text-[10px] text-violet-700 dark:bg-violet-950 dark:text-violet-200">
                {length(@dice_history)}
              </span>
            </summary>

            <div
              id="dice-history-overlay"
              class="dice-history-popover rounded-3xl border border-violet-200 bg-white/95 p-4 text-left shadow-2xl shadow-slate-950/15 backdrop-blur dark:border-violet-700 dark:bg-slate-950/95"
            >
              <div>
                <p class="text-[10px] font-bold uppercase tracking-[0.28em] text-violet-500">
                  Histórico de dados
                </p>
                <p class="mt-1 text-xs text-slate-500 dark:text-slate-400">
                  Últimas tiradas de la sesión
                </p>
              </div>
              <p :if={@dice_history == []} class="mt-4 text-sm text-slate-500 dark:text-slate-400">
                Sin tiradas todavía.
              </p>
              <div :if={@dice_history != []} class="mt-4 max-h-80 space-y-2 overflow-y-auto pr-1">
                <button
                  :for={roll <- Enum.reverse(@dice_history)}
                  type="button"
                  class="block w-full cursor-pointer rounded-2xl border border-amber-200 bg-amber-50/80 px-3 py-2 text-left transition hover:border-amber-300 hover:bg-amber-100/80 focus:outline-none focus:ring-2 focus:ring-amber-300 dark:border-amber-800 dark:bg-amber-900/20 dark:hover:border-amber-600 dark:hover:bg-amber-900/35 dark:focus:ring-amber-600"
                  data-roll-target={dice_roll_target_id(roll)}
                >
                  <div class="flex items-center justify-between gap-2">
                    <span class="truncate text-xs font-semibold text-slate-800 dark:text-slate-100">
                      {roll.actor_name}
                    </span>
                    <span class="rounded-full bg-amber-100 px-2 py-0.5 text-xs font-bold text-amber-700 dark:bg-amber-950 dark:text-amber-200">
                      {roll.total}
                    </span>
                  </div>
                  <p class="mt-1 truncate text-[11px] text-slate-500 dark:text-slate-400">
                    {roll.reason || "Tirada"}
                  </p>
                  <p class="mt-1 text-[11px] text-slate-700 dark:text-slate-300">
                    {roll.summary}
                  </p>
                </button>
              </div>
            </div>
          </details>

          <%= for {player, slot_class} <- character_slots(@players) do %>
            <aside class={[
              "character-panel",
              slot_class,
              active_character_class(player, @active_actor)
            ]}>
              <%= if player do %>
                <p class="text-[10px] font-bold uppercase tracking-[0.25em] text-sky-500">
                  Personaje
                </p>
                <h2 class="mt-2 text-lg font-semibold text-slate-950 dark:text-slate-50">
                  {player.name}
                </h2>
                <p :if={player.role} class="mt-1 text-sm text-slate-500 dark:text-slate-400">
                  {player.role}
                </p>
                <div class="mt-auto rounded-2xl border border-dashed border-slate-200 px-3 py-2 text-xs text-slate-400 dark:border-slate-700 dark:text-slate-500">
                  <%= if human_controlled_player?(player) do %>
                    Controlado por ti
                  <% else %>
                    Stats D&D próximamente
                  <% end %>
                </div>
              <% else %>
                <p class="text-[10px] font-bold uppercase tracking-[0.25em] text-slate-400">
                  Personaje
                </p>
                <div class="mt-auto text-sm font-medium text-slate-400 dark:text-slate-500">
                  Esperando jugador
                </div>
              <% end %>
            </aside>
          <% end %>

          <main id="spectator-chat" class="chat-panel" phx-hook="ScrollControl">
            <button
              type="button"
              class="scroll-resume-button rounded-full border border-violet-200 bg-white/95 px-4 py-2 text-sm font-semibold text-violet-700 shadow-lg shadow-slate-950/10 transition hover:border-violet-300 hover:bg-violet-50 dark:border-violet-700 dark:bg-slate-950/95 dark:text-violet-200 dark:hover:bg-violet-950"
              data-scroll-resume
              hidden
            >
              Bajar al final
            </button>

            <div id="spectator-events" phx-update="stream" class="chat-scroll space-y-4">
              <div
                :for={{dom_id, event} <- @streams.events}
                id={dom_id}
                phx-hook="Typewriter"
                phx-update="ignore"
                data-animate="true"
                data-event-id={event.id}
                class={[
                  "spectator-event rounded-xl border px-4 py-3",
                  actor_border_class(event)
                ]}
              >
                <div class="mb-2 flex items-center gap-2">
                  <span class={["text-xs font-bold uppercase tracking-wider", actor_name_color(event)]}>
                    {event.actor_name || "System"}
                  </span>
                  <%= if event.actor_role do %>
                    <span class="rounded bg-slate-100 px-1.5 py-0.5 text-[10px] font-medium uppercase tracking-wider text-slate-400 dark:bg-slate-800">
                      {event.actor_role}
                    </span>
                  <% end %>
                </div>
                <div :if={event.dice_results != []} class="mb-3 space-y-2">
                  <div
                    :for={roll <- event.dice_results}
                    id={dice_roll_target_id(roll)}
                    class="dice-result-target rounded-2xl border border-amber-200 bg-amber-50 px-3 py-2 dark:border-amber-800 dark:bg-amber-900/20"
                    data-roll-id={roll.id}
                  >
                    <div class="flex flex-wrap items-center gap-2 text-xs">
                      <span class="font-bold uppercase tracking-wider text-amber-700 dark:text-amber-300">
                        Tirada
                      </span>
                      <span class="font-semibold text-slate-800 dark:text-slate-100">
                        {roll.actor_name}
                      </span>
                      <span class="text-slate-500 dark:text-slate-400">
                        {roll.reason || "acción"}
                      </span>
                    </div>
                    <p class="mt-1 text-sm font-semibold text-slate-900 dark:text-slate-100">
                      {roll.summary}
                    </p>
                  </div>
                </div>
                <div class="typewriter-content">
                  <%= for block <- split_text_blocks(event.text) do %>
                    <%= case block do %>
                      <% {:thought, text} -> %>
                        <p class="tw-block whitespace-pre-line text-sm italic text-slate-400 dark:text-slate-500">
                          {text}
                        </p>
                      <% {:dialogue, text} -> %>
                        <p class="tw-block whitespace-pre-line text-sm text-slate-800 dark:text-slate-200">
                          {text}
                        </p>
                    <% end %>
                  <% end %>
                </div>
              </div>
            </div>

            <div
              :if={human_input_available?(@human_input_status)}
              id="human-input-composer"
              class={[
                "human-input-composer rounded-3xl border p-3 shadow-lg",
                human_input_waiting?(@human_input_status) && "human-input-composer-waiting"
              ]}
            >
              <div class="mb-2 flex flex-col gap-1 sm:flex-row sm:items-center sm:justify-between">
                <div>
                  <p class="text-[10px] font-bold uppercase tracking-[0.24em] text-sky-600 dark:text-sky-300">
                    Tu acción
                  </p>
                  <p
                    id="human-input-status-text"
                    class="mt-1 text-xs text-slate-500 dark:text-slate-400"
                  >
                    {human_input_status_text(@human_input_status, @players)}
                  </p>
                </div>
                <span
                  :if={human_input_queued_count(@human_input_status) > 0}
                  id="human-input-queued-count"
                  class="rounded-full bg-sky-100 px-2.5 py-1 text-xs font-bold text-sky-700 dark:bg-sky-950 dark:text-sky-200"
                >
                  {human_input_queued_count(@human_input_status)} en cola
                </span>
              </div>
              <.form for={@human_input_form} id="human-input-form" phx-submit="submit_human_input">
                <div class="flex flex-col gap-2 sm:flex-row">
                  <textarea
                    id="human-input-text"
                    name="human_input[text]"
                    class="textarea textarea-sm min-h-20 flex-1 resize-none bg-white/95 dark:bg-slate-950/95"
                    placeholder="Escribe exactamente lo que hace o dice tu personaje..."
                    required
                  >{Phoenix.HTML.Form.normalize_value("textarea", @human_input_form[:text].value)}</textarea>
                  <button
                    id="human-input-submit"
                    type="submit"
                    class="btn btn-primary sm:self-stretch"
                    phx-disable-with="Enviando..."
                  >
                    Enviar acción
                  </button>
                </div>
              </.form>
            </div>
          </main>

          <div
            :if={@active_dice_roll}
            id="dice-roll-modal"
            class="dice-roll-modal"
            phx-hook="DiceRollModal"
            data-roll-id={@active_dice_roll.id}
          >
            <div class="dice-roll-card rounded-[2rem] border border-amber-200 bg-white/95 p-6 text-center shadow-2xl shadow-slate-950/25 backdrop-blur dark:border-amber-700 dark:bg-slate-950/95">
              <p class="text-[10px] font-bold uppercase tracking-[0.3em] text-amber-500">
                Tirada de dados
              </p>
              <h2 class="mt-2 text-xl font-semibold text-slate-950 dark:text-slate-50">
                {@active_dice_roll.actor_name}
              </h2>
              <p class="mt-1 text-sm text-slate-500 dark:text-slate-400">
                {@active_dice_roll.reason || "Tirada"}
              </p>
              <div class="mt-5 flex flex-wrap justify-center gap-3">
                <div
                  :for={face <- @active_dice_roll.faces}
                  class="die-face rounded-2xl border border-amber-300 bg-amber-50 text-amber-900 shadow-sm dark:border-amber-700 dark:bg-amber-950 dark:text-amber-100"
                  data-sides={face_sides(face)}
                >
                  <span class="text-[10px] font-bold uppercase text-amber-500">
                    {face.label}
                  </span>
                  <span
                    class="die-value text-2xl font-black"
                    data-final-value={face.value}
                    data-sides={face_sides(face)}
                  >
                    {face.value}
                  </span>
                </div>
              </div>
              <div class="die-total mt-5 rounded-2xl bg-slate-950 px-4 py-3 text-white dark:bg-slate-100 dark:text-slate-950">
                <p class="text-xs uppercase tracking-[0.22em] opacity-70">Resultado</p>
                <p
                  class="die-total-value mt-1 text-4xl font-black"
                  data-final-value={@active_dice_roll.total}
                >
                  {@active_dice_roll.total}
                </p>
              </div>
              <p class="die-summary mt-3 text-sm font-semibold text-slate-700 dark:text-slate-200">
                {@active_dice_roll.summary}
              </p>
              <button
                type="button"
                data-close-dice-modal
                class="mt-5 rounded-full border border-slate-200 px-4 py-2 text-sm font-semibold text-slate-600 hover:bg-slate-50 dark:border-slate-700 dark:text-slate-300 dark:hover:bg-slate-900"
              >
                Cerrar
              </button>
            </div>
          </div>
        </div>
      </section>
    </Layouts.app>
    """
  end

  defp update_players(_players, %{type: :session_started, players: new_players})
       when is_list(new_players) do
    Enum.map(new_players, &normalize_player/1)
  end

  defp update_players(players, %{actor_id: "dm"}), do: players

  defp update_players(players, _event), do: players

  defp normalize_human_input_status(status) when is_map(status) do
    %{
      human_player_id: status[:human_player_id] || status["human_player_id"],
      awaiting_player_id: status[:awaiting_player_id] || status["awaiting_player_id"],
      queued_count: status[:queued_count] || status["queued_count"] || 0,
      current_turn: status[:current_turn] || status["current_turn"],
      can_submit: status[:can_submit] || status["can_submit"] || false,
      loop_active: status[:loop_active] || status["loop_active"] || false
    }
  end

  defp normalize_human_input_status(_status) do
    %{
      human_player_id: nil,
      awaiting_player_id: nil,
      queued_count: 0,
      current_turn: nil,
      can_submit: false,
      loop_active: false
    }
  end

  defp human_input_available?(%{human_player_id: player_id}) when is_binary(player_id), do: true
  defp human_input_available?(_status), do: false

  defp human_input_waiting?(%{human_player_id: player_id, awaiting_player_id: player_id})
       when is_binary(player_id),
       do: true

  defp human_input_waiting?(_status), do: false

  defp human_input_queued_count(%{queued_count: count}) when is_integer(count), do: count
  defp human_input_queued_count(_status), do: 0

  defp human_input_status_text(status, players) do
    player_name = human_player_name(status, players)

    cond do
      human_input_waiting?(status) ->
        "Te toca con #{player_name}. La partida está esperando tu respuesta."

      human_input_queued_count(status) > 0 ->
        "Tu próxima acción de #{player_name} ya está en cola. Puedes añadir otra si quieres encadenar intención."

      true ->
        "Puedes escribir como #{player_name} en cualquier momento; si no es tu turno, quedará en cola."
    end
  end

  defp human_player_name(%{human_player_id: player_id}, players) when is_binary(player_id) do
    Enum.find_value(players, player_id, fn
      %{id: ^player_id, name: name} when is_binary(name) -> name
      _player -> false
    end)
  end

  defp human_player_name(_status, _players), do: "tu personaje"

  defp human_controlled_player?(%{controlled_by: controlled_by}) do
    controlled_by in [:human, "human"]
  end

  defp human_controlled_player?(_player), do: false

  defp human_input_error(%{reason: :blank_input}), do: "Escribe una acción antes de enviarla."

  defp human_input_error(%{reason: :human_player_not_configured}),
    do: "No hay personaje humano configurado en esta sesión."

  defp human_input_error(%{reason: :session_not_found}), do: "La sesión ya no está disponible."
  defp human_input_error(%{reason: :invalid_phase}), do: "La partida todavía no admite acciones."
  defp human_input_error(_reason), do: "No se pudo enviar la acción."

  defp event_entry(event) do
    %{
      id: event[:id] || "event-#{:erlang.unique_integer([:positive])}",
      actor_id: event[:actor_id],
      actor_name: event[:actor_name] || "Unknown",
      actor_role: event[:actor_role],
      text: format_event(event),
      event_type: event[:type],
      dice_results: normalize_dice_rolls(event[:dice_results] || [])
    }
  end

  defp normalize_player(player) do
    %{
      id: player[:id] || player["id"],
      name: player[:name] || player["name"] || player[:id] || player["id"],
      role: player[:role] || player["role"],
      controlled_by: player[:controlled_by] || player["controlled_by"] || :ai
    }
  end

  defp normalize_dice_rolls(results) when is_list(results) do
    Enum.map(results, &normalize_dice_roll/1)
  end

  defp normalize_dice_rolls(_results), do: []

  defp normalize_dice_roll(roll) do
    actor_id = roll[:actor_id] || roll["actor_id"]
    actor_name = roll[:actor_name] || roll["actor_name"] || actor_id || "Desconocido"
    dice = roll[:dice] || roll["dice"] || roll[:expression] || roll["expression"] || "dados"
    reason = roll[:reason] || roll["reason"]
    total = roll[:total] || roll["total"] || "?"
    dc = roll[:dc] || roll["dc"]
    outcome = roll[:outcome] || roll["outcome"]
    faces = normalize_dice_faces(roll[:rolls] || roll["rolls"], total)

    %{
      id:
        roll[:event_id] || roll["event_id"] || roll[:id] || roll["id"] ||
          "dice-#{System.unique_integer([:positive])}",
      actor_id: actor_id,
      actor_name: actor_name,
      reason: reason,
      dice: dice,
      total: total,
      dc: dc,
      outcome: outcome,
      faces: faces,
      summary:
        roll[:summary] || roll["summary"] ||
          format_dice_event(%{dice: dice, total: total, dc: dc, outcome: outcome})
    }
  end

  defp normalize_dice_faces(rolls, _fallback_total) when is_list(rolls) and rolls != [] do
    rolls
    |> Enum.flat_map(fn roll ->
      sides = roll[:sides] || roll["sides"]
      values = roll[:values] || roll["values"] || []
      label = if sides, do: "d#{sides}", else: roll[:term] || roll["term"] || "d?"

      Enum.map(values, &%{label: label, value: &1})
    end)
  end

  defp normalize_dice_faces(_rolls, fallback_total) do
    [%{label: "total", value: fallback_total}]
  end

  defp face_sides(%{label: "d" <> sides}), do: sides
  defp face_sides(_face), do: "20"

  defp dice_roll_target_id(%{id: id}), do: dice_roll_target_id(id)
  defp dice_roll_target_id(id), do: "dice-result-#{id}"

  defp player_slot_classes do
    [
      "character-panel-top-left",
      "character-panel-top-right",
      "character-panel-bottom-left",
      "character-panel-bottom-right"
    ]
  end

  defp character_slots(players) do
    players = Enum.take(players, 4)
    padding = List.duplicate(nil, max(4 - length(players), 0))

    Enum.zip(players ++ padding, player_slot_classes())
  end

  defp active_character_class(%{id: actor_id}, actor_id), do: "character-panel-active"
  defp active_character_class(_player, _active_actor), do: nil

  defp format_event(%{type: type} = event) do
    case type do
      :session_started ->
        event[:text] || "Session started"

      :turn_completed ->
        event[:spoken_text] || "..."

      :dice_rolled ->
        "Tirada de dados: #{event[:summary] || format_dice_event(event)}"

      :turn_failed ->
        "Failed: #{format_reason(event[:reason])}"

      _ ->
        "#{type}"
    end
  end

  defp format_event(_event), do: "Unknown event"

  defp format_reason(reason) when is_atom(reason), do: to_string(reason)
  defp format_reason(%{reason: reason}), do: to_string(reason)
  defp format_reason(reason), do: inspect(reason)

  defp format_dice_event(event) do
    dice = event[:dice] || "dados"
    total = event[:total] || "?"
    dc = if event[:dc], do: " vs DC #{event[:dc]}", else: ""
    outcome = if event[:outcome], do: " (#{event[:outcome]})", else: ""

    "#{dice} = #{total}#{dc}#{outcome}"
  end

  defp actor_border_class(%{event_type: :session_started}),
    do: "border-slate-200 bg-slate-50 dark:border-slate-700 dark:bg-slate-800"

  defp actor_border_class(%{event_type: :turn_failed}),
    do: "border-red-200 bg-red-50 dark:border-red-800 dark:bg-red-900/20"

  defp actor_border_class(%{event_type: :dice_rolled}),
    do: "border-amber-200 bg-amber-50 dark:border-amber-800 dark:bg-amber-900/20"

  defp actor_border_class(%{actor_id: "dm"}),
    do: "border-violet-200 bg-violet-50 dark:border-violet-800 dark:bg-violet-900/20"

  defp actor_border_class(_),
    do: "border-sky-200 bg-sky-50 dark:border-sky-800 dark:bg-sky-900/20"

  defp actor_name_color(%{event_type: :session_started}),
    do: "text-slate-600 dark:text-slate-300"

  defp actor_name_color(%{actor_id: "dm"}), do: "text-violet-600 dark:text-violet-400"
  defp actor_name_color(_), do: "text-sky-600 dark:text-sky-400"

  defp split_text_blocks(text) when is_binary(text) do
    ~r/(\*[^*]+\*)/
    |> Regex.split(text, include_captures: true)
    |> Enum.chunk_every(2, 2, [""])
    |> Enum.flat_map(fn
      [dialogue, "*" <> inner] ->
        blocks = []

        blocks =
          if dialogue == "", do: blocks, else: blocks ++ [{:dialogue, String.trim(dialogue)}]

        blocks ++ [{:thought, String.trim(String.trim_trailing(inner, "*"))}]

      [dialogue, ""] ->
        if dialogue == "", do: [], else: [{:dialogue, String.trim(dialogue)}]

      [single] ->
        if single == "", do: [], else: [{:dialogue, String.trim(single)}]
    end)
  end

  defp split_text_blocks(_), do: []
end
