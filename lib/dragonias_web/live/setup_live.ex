defmodule DragoniasWeb.SetupLive do
  @moduledoc """
  LiveView for creating a new D&D session.

  Collects scenario selection, DM personality, and 2–4 player characters,
  then starts the session via SessionSupervisor and redirects to the spectator view.
  """

  use DragoniasWeb, :live_view

  alias Dragonias.Session.SessionSupervisor

  @scenarios [
    "Dungeon Crawl",
    "Tavern Encounter",
    "Dragon's Lair"
  ]

  @dnd_classes [
    "Barbarian",
    "Bard",
    "Cleric",
    "Druid",
    "Fighter",
    "Monk",
    "Paladin",
    "Ranger",
    "Rogue",
    "Sorcerer",
    "Warlock",
    "Wizard"
  ]

  @dm_personalities [
    "Cinematic and ominous, with a taste for moral dilemmas and sudden reversals.",
    "Warm, theatrical, and mischievous; rewards clever plans more than brute force.",
    "Dry and sardonic, but fair; makes every room feel dangerous and lived-in.",
    "Epic and mythic, with ancient prophecies, heavy choices, and dramatic stakes."
  ]

  @character_templates [
    %{
      "name" => "Kael Bronzewick",
      "role" => "Fighter",
      "description" =>
        "Veteran sellsword with a cracked lucky coin, terrified of failing another squad and hiding it behind blunt jokes."
    },
    %{
      "name" => "Mira Ashvale",
      "role" => "Wizard",
      "description" =>
        "Runaway academy prodigy who treats magic like a puzzle, speaks too fast, and secretly wants someone to trust her."
    },
    %{
      "name" => "Nox Vellum",
      "role" => "Rogue",
      "description" =>
        "Polite thief with immaculate manners, a debt to the wrong people, and a habit of planning exits before greetings."
    },
    %{
      "name" => "Seren Dawnmantle",
      "role" => "Cleric",
      "description" =>
        "Kind healer whose faith was shaken by a miracle gone wrong; gentle voice, stubborn spine, and no patience for cruelty."
    },
    %{
      "name" => "Rurik Mossbeard",
      "role" => "Druid",
      "description" =>
        "Gruff wanderer who listens to animals before people, distrusts cities, and carries seeds from a burned sacred grove."
    },
    %{
      "name" => "Lyra Quickstep",
      "role" => "Bard",
      "description" =>
        "Cheerful storyteller collecting heroic songs, secretly rewriting her own cowardly past into something braver."
    }
  ]

  @min_players 2
  @max_players 4

  @impl true
  def mount(_params, _session, socket) do
    initial_players =
      Enum.map(0..(@min_players - 1), fn i ->
        %{"name" => "", "role" => "", "description" => "", "index" => i}
      end)

    form =
      %{
        "scenario" => "",
        "dm_personality" => "",
        "human_player_index" => "",
        "players" => initial_players
      }
      |> to_form(as: :setup)

    {:ok,
     socket
     |> assign(:form, form)
     |> assign(:player_count, @min_players)
     |> assign(:max_players, @max_players)
     |> assign(:min_players, @min_players)
     |> assign(:scenarios, @scenarios)
     |> assign(:dnd_classes, @dnd_classes)
     |> assign(:errors, %{})
     |> assign(:touched, MapSet.new())}
  end

  @impl true
  def handle_event("add_player", _params, socket) do
    if socket.assigns.player_count >= @max_players do
      {:noreply, socket}
    else
      new_count = socket.assigns.player_count + 1
      form = rebuild_form(socket, new_count)

      {:noreply,
       socket
       |> assign(:player_count, new_count)
       |> assign(:form, form)}
    end
  end

  def handle_event("remove_player", %{"index" => index_str}, socket) do
    index = String.to_integer(index_str)

    if socket.assigns.player_count <= @min_players do
      {:noreply, socket}
    else
      new_count = socket.assigns.player_count - 1

      current_players = get_current_players(socket)
      filtered = Enum.reject(current_players, fn p -> p["index"] == index end)
      reindexed = reindex_players(filtered)

      form = build_form_from_players(socket, reindexed)

      {:noreply,
       socket
       |> assign(:player_count, new_count)
       |> assign(:form, form)}
    end
  end

  def handle_event("randomize", _params, socket) do
    form = build_random_form(socket.assigns.player_count)

    {:noreply,
     socket
     |> assign(:form, form)
     |> assign(:errors, %{})
     |> assign(:touched, MapSet.new())}
  end

  def handle_event("validate", %{"setup" => setup_params}, socket) do
    touched = track_touched(setup_params, socket)
    errors = validate_setup(setup_params, touched)
    form = build_form_from_params(setup_params)

    {:noreply,
     socket
     |> assign(:form, form)
     |> assign(:errors, errors)
     |> assign(:touched, touched)}
  end

  def handle_event("save", %{"setup" => setup_params}, socket) do
    errors = validate_setup(setup_params, nil)

    if errors != %{} do
      form = build_form_from_params(setup_params)

      {:noreply,
       socket
       |> assign(:form, form)
       |> assign(:errors, errors)}
    else
      session_id = generate_session_id()
      llm_client = Application.fetch_env!(:dragonias, :llm_client)

      {player_ids, player_config} = build_player_data(setup_params)

      opts = [
        session_id: session_id,
        dm_id: "dm",
        player_ids: player_ids,
        seed: "seed-#{session_id}",
        llm_client: llm_client,
        personality: setup_params["dm_personality"],
        scenario: setup_params["scenario"],
        player_config: player_config
      ]

      case SessionSupervisor.start_session(opts) do
        {:ok, _pid} ->
          {:noreply, push_navigate(socket, to: "/sessions/#{session_id}")}

        {:error, reason} ->
          {:noreply,
           socket
           |> put_flash(:error, "Failed to start session: #{inspect(reason)}")}
      end
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <section class="mx-auto max-w-2xl space-y-6">
        <div class="space-y-3">
          <p class="text-xs font-semibold uppercase tracking-[0.3em] text-violet-600">
            New Session
          </p>
          <h1 class="text-2xl font-semibold tracking-tight text-slate-950 dark:text-slate-50">
            Configure your adventure
          </h1>
        </div>

        <.form for={@form} id="session-setup-form" phx-change="validate" phx-submit="save">
          <div class="mb-4 rounded-2xl border border-violet-200 bg-violet-50 p-3 dark:border-violet-900/60 dark:bg-violet-950/30">
            <div class="flex flex-col gap-3 sm:flex-row sm:items-center sm:justify-between">
              <div>
                <p class="text-sm font-semibold text-violet-950 dark:text-violet-100">
                  Fast testing setup
                </p>
                <p class="text-xs text-violet-700 dark:text-violet-300">
                  Generate a coherent scenario, DM style, and character party instantly.
                </p>
              </div>
              <button
                id="randomize-setup-btn"
                type="button"
                phx-click="randomize"
                class="btn btn-sm btn-secondary"
              >
                Randomize form
              </button>
            </div>
          </div>

          <%!-- Scenario select --%>
          <div class="fieldset mb-4">
            <label>
              <span class="label mb-1">Scenario</span>
              <select
                id="setup-scenario-select"
                name="setup[scenario]"
                class={[
                  "w-full select",
                  @errors[:scenario] && "select-error"
                ]}
              >
                <option value="">Choose a scenario...</option>
                <%= for scenario <- @scenarios do %>
                  <option value={scenario} selected={@form[:scenario].value == scenario}>
                    {scenario}
                  </option>
                <% end %>
              </select>
            </label>
            <p :if={@errors[:scenario]} class="mt-1.5 flex gap-2 items-center text-sm text-error">
              <.icon name="hero-exclamation-circle" class="size-5" />
              {@errors[:scenario]}
            </p>
          </div>

          <%!-- DM personality --%>
          <div class="fieldset mb-4">
            <label>
              <span class="label mb-1">DM Personality</span>
              <textarea
                id="setup-dm-personality"
                name="setup[dm_personality]"
                class={[
                  "w-full textarea",
                  @errors[:dm_personality] && "textarea-error"
                ]}
                placeholder="Describe the DM's personality..."
                rows={3}
              >{Phoenix.HTML.Form.normalize_value("textarea", @form[:dm_personality].value)}</textarea>
            </label>
            <p
              :if={@errors[:dm_personality]}
              class="mt-1.5 flex gap-2 items-center text-sm text-error"
            >
              <.icon name="hero-exclamation-circle" class="size-5" />
              {@errors[:dm_personality]}
            </p>
          </div>

          <%!-- Human-controlled character --%>
          <div class="fieldset mb-4 rounded-2xl border border-sky-200 bg-sky-50 p-3 dark:border-sky-900/60 dark:bg-sky-950/30">
            <label>
              <span class="label mb-1">Tu personaje</span>
              <select
                id="setup-human-player-select"
                name="setup[human_player_index]"
                class={[
                  "w-full select",
                  @errors[:human_player_index] && "select-error"
                ]}
              >
                <option value="">Todos los personajes usan IA</option>
                <%= for i <- 0..(@player_count - 1) do %>
                  <option value={i} selected={human_player_selected?(@form, i)}>
                    {human_player_label(@form, i)}
                  </option>
                <% end %>
              </select>
            </label>
            <p class="mt-1.5 text-xs text-sky-700 dark:text-sky-300">
              Si eliges uno, podrás escribir sus acciones durante la partida. Si escribes fuera de turno, quedarán en cola.
            </p>
            <p
              :if={@errors[:human_player_index]}
              class="mt-1.5 flex gap-2 items-center text-sm text-error"
            >
              <.icon name="hero-exclamation-circle" class="size-5" />
              {@errors[:human_player_index]}
            </p>
          </div>

          <%!-- Player characters --%>
          <div class="space-y-3 mb-4">
            <div class="flex items-center justify-between">
              <span class="label">Player Characters ({@player_count}/{@max_players})</span>
              <button
                :if={@player_count < @max_players}
                id="add-player-btn"
                type="button"
                phx-click="add_player"
                class="btn btn-sm btn-soft"
              >
                + Add Player
              </button>
            </div>

            <%= for i <- 0..(@player_count - 1) do %>
              <div class="rounded-xl border border-slate-200 bg-slate-50 p-3">
                <div class="flex gap-3 items-start">
                  <div class="flex-1">
                    <input
                      type="text"
                      name={"setup[players][#{i}][name]"}
                      id={"setup-players-#{i}-name"}
                      value={player_field_value(@form, i, "name")}
                      placeholder="Name"
                      class={[
                        "w-full input input-sm",
                        Map.has_key?(@errors, {:player, i, "name"}) && "input-error"
                      ]}
                    />
                    <p
                      :if={Map.has_key?(@errors, {:player, i, "name"})}
                      class="mt-1 text-xs text-error"
                    >
                      {@errors[{:player, i, "name"}]}
                    </p>
                  </div>
                  <div class="flex-1">
                    <select
                      name={"setup[players][#{i}][role]"}
                      id={"setup-players-#{i}-role"}
                      class={[
                        "w-full select select-sm",
                        Map.has_key?(@errors, {:player, i, "role"}) && "select-error"
                      ]}
                    >
                      <option value="">Choose a class...</option>
                      <%= for cls <- @dnd_classes do %>
                        <option value={cls} selected={player_field_value(@form, i, "role") == cls}>
                          {cls}
                        </option>
                      <% end %>
                    </select>
                    <p
                      :if={Map.has_key?(@errors, {:player, i, "role"})}
                      class="mt-1 text-xs text-error"
                    >
                      {@errors[{:player, i, "role"}]}
                    </p>
                  </div>
                  <button
                    :if={@player_count > @min_players}
                    type="button"
                    phx-click="remove_player"
                    phx-value-index={i}
                    class="remove-player-btn btn btn-sm btn-ghost text-error"
                    data-index={i}
                  >
                    <.icon name="hero-x-mark" class="size-4" />
                  </button>
                </div>
                <textarea
                  name={"setup[players][#{i}][description]"}
                  id={"setup-players-#{i}-description"}
                  class={[
                    "mt-3 w-full textarea textarea-sm",
                    Map.has_key?(@errors, {:player, i, "description"}) && "textarea-error"
                  ]}
                  placeholder="Backstory, flaws, goals, fears, tone of voice..."
                  rows={3}
                >{Phoenix.HTML.Form.normalize_value("textarea", player_field_value(@form, i, "description"))}</textarea>
                <p
                  :if={Map.has_key?(@errors, {:player, i, "description"})}
                  class="mt-1 text-xs text-error"
                >
                  {@errors[{:player, i, "description"}]}
                </p>
              </div>
            <% end %>

            <p :if={@errors[:players]} class="mt-1.5 flex gap-2 items-center text-sm text-error">
              <.icon name="hero-exclamation-circle" class="size-5" />
              {@errors[:players]}
            </p>
          </div>

          <%!-- Submit button --%>
          <button type="submit" id="start-session-btn" class="btn btn-primary w-full">
            Start Adventure
          </button>
        </.form>
      </section>
    </Layouts.app>
    """
  end

  # --- Private Helpers ---

  defp validate_setup(params, touched) do
    players = parse_players(params)

    _valid_players = Enum.filter(players, &player_complete?/1)

    errors = %{}

    errors =
      if blank?(params["scenario"]) and field_touched?(touched, :scenario),
        do: Map.put(errors, :scenario, "Please select a scenario"),
        else: errors

    errors =
      if blank?(params["dm_personality"]) and field_touched?(touched, :dm_personality),
        do: Map.put(errors, :dm_personality, "DM personality is required"),
        else: errors

    selected_human_index = normalize_human_player_index(params["human_player_index"])

    complete_player_indices =
      players
      |> Enum.filter(&player_complete?/1)
      |> Enum.map(& &1["index"])
      |> MapSet.new()

    errors =
      if not is_nil(selected_human_index) and
           field_touched?(touched, :human_player_index) and
           not MapSet.member?(complete_player_indices, selected_human_index),
         do: Map.put(errors, :human_player_index, "Choose a completed character"),
         else: errors

    Enum.reduce(Enum.with_index(players), errors, fn {player, idx}, acc ->
      has_name = not blank?(player["name"])
      has_role = not blank?(player["role"])
      has_description = not blank?(player["description"])
      has_any_field = has_name or has_role or has_description
      name_touched = field_touched?(touched, {:player, idx, "name"})
      role_touched = field_touched?(touched, {:player, idx, "role"})
      description_touched = field_touched?(touched, {:player, idx, "description"})

      acc
      |> maybe_add_field_error(
        has_name == false and has_any_field and name_touched,
        idx,
        "name",
        "Player name is required"
      )
      |> maybe_add_field_error(
        has_role == false and has_any_field and role_touched,
        idx,
        "role",
        "Player role is required"
      )
      |> maybe_add_field_error(
        has_description == false and has_any_field and description_touched,
        idx,
        "description",
        "Player description is required"
      )
    end)
  end

  defp maybe_add_field_error(errors, true, idx, field, msg),
    do: Map.put(errors, {:player, idx, field}, msg)

  defp maybe_add_field_error(errors, false, _idx, _field, _msg), do: errors

  defp track_touched(params, socket) do
    prev = socket.assigns.touched

    touched =
      if not blank?(params["scenario"]),
        do: MapSet.put(prev, :scenario),
        else: prev

    touched =
      if not blank?(params["dm_personality"]),
        do: MapSet.put(touched, :dm_personality),
        else: touched

    touched =
      if not blank?(params["human_player_index"]),
        do: MapSet.put(touched, :human_player_index),
        else: touched

    players = parse_players(params)

    Enum.reduce(Enum.with_index(players), touched, fn {player, idx}, acc ->
      acc
      |> then(fn a ->
        if not blank?(player["name"]), do: MapSet.put(a, {:player, idx, "name"}), else: a
      end)
      |> then(fn a ->
        if not blank?(player["role"]), do: MapSet.put(a, {:player, idx, "role"}), else: a
      end)
      |> then(fn a ->
        if not blank?(player["description"]),
          do: MapSet.put(a, {:player, idx, "description"}),
          else: a
      end)
    end)
  end

  defp field_touched?(nil, _field), do: true
  defp field_touched?(touched, field), do: MapSet.member?(touched, field)

  defp player_complete?(%{"name" => name, "role" => role, "description" => description}),
    do: not blank?(name) and not blank?(role) and not blank?(description)

  defp parse_players(params) do
    case params["players"] do
      players when is_list(players) ->
        Enum.with_index(players)
        |> Enum.map(fn {player, idx} ->
          normalize_player(player, idx)
        end)

      players when is_map(players) ->
        players
        |> Enum.sort_by(fn {k, _v} -> String.to_integer(k) end)
        |> Enum.with_index()
        |> Enum.map(fn {{_k, player}, idx} ->
          normalize_player(player, idx)
        end)

      _ ->
        Enum.map(0..(@min_players - 1), fn i ->
          %{"name" => "", "role" => "", "description" => "", "index" => i}
        end)
    end
  end

  defp normalize_player(player, idx) do
    %{
      "name" => player["name"] || "",
      "role" => player["role"] || "",
      "description" => player["description"] || "",
      "index" => idx
    }
  end

  defp blank?(nil), do: true
  defp blank?(""), do: true
  defp blank?(s) when is_binary(s), do: String.trim(s) == ""
  defp blank?(_), do: false

  defp normalize_human_player_index(value) when is_binary(value) do
    value = String.trim(value)

    cond do
      value == "" -> nil
      String.match?(value, ~r/^\d+$/) -> String.to_integer(value)
      true -> nil
    end
  end

  defp normalize_human_player_index(value) when is_integer(value), do: value
  defp normalize_human_player_index(_value), do: nil

  defp generate_session_id do
    :crypto.strong_rand_bytes(8) |> Base.encode16(case: :lower)
  end

  defp build_player_data(params) do
    players =
      params
      |> parse_players()
      |> Enum.filter(&player_complete?/1)

    human_player_index = normalize_human_player_index(params["human_player_index"])

    player_ids = Enum.map(players, fn p -> "player-#{p["index"]}" end)

    player_config =
      players
      |> Enum.map(fn p ->
        id = "player-#{p["index"]}"

        controlled_by =
          if p["index"] == human_player_index do
            :human
          else
            :ai
          end

        {id,
         %{
           character_name: p["name"],
           personality: p["role"],
           description: p["description"],
           controlled_by: controlled_by
         }}
      end)
      |> Map.new()

    {player_ids, player_config}
  end

  defp get_current_players(socket) do
    form = socket.assigns.form
    player_count = socket.assigns.player_count

    Enum.map(0..(player_count - 1), fn i ->
      %{
        "name" => player_field_value(form, i, "name") || "",
        "role" => player_field_value(form, i, "role") || "",
        "description" => player_field_value(form, i, "description") || "",
        "index" => i
      }
    end)
  end

  defp reindex_players(players) do
    players
    |> Enum.with_index()
    |> Enum.map(fn {player, idx} -> Map.put(player, "index", idx) end)
  end

  defp rebuild_form(socket, new_count) do
    current_players = get_current_players(socket)

    players =
      current_players ++
        [%{"name" => "", "role" => "", "description" => "", "index" => new_count - 1}]

    build_form_from_players(socket, players)
  end

  defp build_random_form(player_count) do
    players =
      @character_templates
      |> Enum.shuffle()
      |> Enum.take(player_count)
      |> Enum.with_index()
      |> Enum.map(fn {player, idx} -> Map.put(player, "index", idx) end)

    %{
      "scenario" => Enum.random(@scenarios),
      "dm_personality" => Enum.random(@dm_personalities),
      "human_player_index" => "",
      "players" => players
    }
    |> to_form(as: :setup)
  end

  defp build_form_from_params(params) do
    players = parse_players(params)

    form_params = %{
      "scenario" => params["scenario"] || "",
      "dm_personality" => params["dm_personality"] || "",
      "human_player_index" => params["human_player_index"] || "",
      "players" => players
    }

    to_form(form_params, as: :setup)
  end

  defp build_form_from_players(socket, players) do
    form_params = %{
      "scenario" => field_value(socket.assigns.form, :scenario),
      "dm_personality" => field_value(socket.assigns.form, :dm_personality),
      "human_player_index" => field_value(socket.assigns.form, :human_player_index),
      "players" => players
    }

    to_form(form_params, as: :setup)
  end

  defp field_value(form, field) do
    case form[field] do
      %Phoenix.HTML.FormField{value: value} -> value || ""
      nil -> ""
    end
  end

  defp player_field_value(form, index, field) do
    case form.source do
      %{"players" => players} when is_list(players) ->
        case Enum.at(players, index) do
          player when is_map(player) -> Map.get(player, field, "")
          _ -> ""
        end

      %{"players" => players} when is_map(players) ->
        player = Map.get(players, Integer.to_string(index), %{})
        Map.get(player, field, "")

      _ ->
        ""
    end
  end

  defp human_player_selected?(form, index) do
    field_value(form, :human_player_index) == Integer.to_string(index)
  end

  defp human_player_label(form, index) do
    name = player_field_value(form, index, "name")
    role = player_field_value(form, index, "role")
    label = if blank?(name), do: "Personaje #{index + 1}", else: name

    if blank?(role), do: label, else: "#{label} (#{role})"
  end
end
