# Tasks: AI D&D Session Loop

## Phase 1: Foundation (Behaviour + State + Infra)

- [x] 1.1 Add `take_turn/2` callback + `@optional_callbacks` to `lib/dragonias/session/runtime.ex`; add `@type context :: %{shared_facts, scenario, turn_history, actor_role}`
- [x] 1.2 Add `State.apply_updates/2` to `lib/dragonias/session/state.ex` — handle `%{op: "append_fact", scope, key, value}` maps; silently skip unknown ops/scopes
- [x] 1.3 Add `DynamicSupervisor` (`Dragonias.Session.DynamicSupervisor`) and `Registry` (`Dragonias.Session.Registry`) to `lib/dragonias/application.ex` child_specs (before Endpoint)
- [x] 1.4 Write unit tests for `State.apply_updates/2` in `test/dragonias/session/state_test.exs` — shared scope, dm scope, player scope, unknown op skip, empty updates
- [x] 1.5 Run `mix test` — verify all 70 existing tests still pass (regression gate)

## Phase 2: Runtime take_turn Implementation

- [x] 2.1 Add `personality`, `scenario` fields to `DmRuntime` struct; accept from `init/1` opts; implement `take_turn/2` GenServer.call — build DM prompt (personality + private_facts + context), call `llm_client.complete/1`, pass through `Validator.validate_and_repair/3`, return `{:ok, envelope}` or `{:error, reason}`
- [x] 2.2 Add `personality`, `scenario`, `character_name` fields to `PlayerRuntime` struct; implement `take_turn/2` identically but build player-specific prompt (excludes DM/other-player private facts)
- [x] 2.3 Update `RuntimeSupervisor.init/1` to pass `personality`, `scenario`, and player config through to runtime child specs
- [x] 2.4 Write `take_turn/2` unit tests in `test/dragonias/session/runtime_test.exs` — mock `ClientMock.complete/1` via Mox; assert `{:ok, %ActionEnvelope{}}` on success, `{:error, {:llm_failed, _}}` on client error, `{:error, {:validation_failed, _}}` on bad JSON; verify prompt isolation (DM sees dm-private, player does not)
- [x] 2.5 Run `mix test` — regression gate

## Phase 3: Director Game Loop

- [x] 3.1 Add `loop_active`, `loop_delay`, `turn_history` fields to Director struct; add `start_loop/1`, `stop_loop/1`, `pause_loop/1` client API (GenServer calls)
- [x] 3.2 Implement `handle_info(:run_turn, ...)` in `lib/dragonias/session/director.ex` — guard on `loop_active`; resolve actor → `RuntimeSupervisor.runtime_pid/2` → `Runtime.take_turn/2`; apply `State.apply_updates/2`; publish `:turn_completed`; advance index; `send_after` next
- [x] 3.3 Implement retry-once-then-skip error recovery — on `take_turn` error, retry once; on second failure publish `:turn_failed` and advance; late `:run_turn` after stop must be discarded
- [x] 3.4 Create `lib/dragonias/session/session_supervisor.ex` — `start_session/1` starts Director under `Dragonias.Session.DynamicSupervisor` with `{:via, Registry, {Dragonias.Session.Registry, session_id}}` name
- [x] 3.5 Write Director loop unit tests in `test/dragonias/session/director_test.exs` — happy path (auto-advance 3 actors), pause/resume/stop, late message discard, retry-once-then-skip, query state between turns
- [x] 3.6 Run `mix test` — regression gate

## Phase 4: Setup LiveView + Wiring

- [x] 4.1 Add `live "/sessions/new", SetupLive` route in `lib/dragonias_web/router.ex`
- [x] 4.2 Create `lib/dragonias_web/live/setup_live.ex` — form with scenario select (≥3 options), DM personality text field, 2–4 player characters (name + role), start button; validate non-empty fields; on submit: generate `session_id`, call `SessionSupervisor.start_session/1`, redirect to `/sessions/{session_id}`
- [x] 4.3 Create `test/dragonias_web/live/setup_live_test.exs` — assert form fields render; submit valid config → assert redirect to `/sessions/:id`; submit with <2 players → assert error; assert Director registered via `Registry.lookup`; assert empty DM personality rejected
- [x] 4.4 Update `SpectatorLive` to handle `:turn_completed` and `:turn_failed` PubSub events in `format_event/1`
- [x] 4.5 Run `mix test` — final regression gate (all 70 + new tests pass)
