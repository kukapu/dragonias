# Design: AI D&D Session Loop

## Technical Approach

Three additive work streams on top of the MVP skeleton: (1) `take_turn/2` callback on the Runtime behaviour, implemented by DmRuntime/PlayerRuntime — builds a visibility-scoped prompt from private facts + shared context, calls the LLM client, validates through the existing Validator; (2) Director `send_after` game loop that resolves the current actor's runtime, invokes `take_turn`, applies state updates, publishes PubSub events, and schedules the next turn; (3) Setup LiveView with form-driven session configuration that starts a named Director under a DynamicSupervisor + Registry and redirects to the spectator view.

## Architecture Decisions

### Decision: `send_after` vs `handle_continue` for game loop

| Option | Tradeoff | Decision |
|--------|----------|----------|
| `Process.send_after(self, :run_turn, delay)` | Non-blocking, GenServer still queryable mid-turn, natural delay between turns | ✅ Chosen |
| `handle_continue` | Blocks GenServer for entire LLM call (5-30s), cannot query state | ❌ Rejected |

**Rationale**: The exploration confirmed `handle_continue` would make the Director unresponsive during LLM calls. With `send_after`, the Director mailbox stays drainable — `handle_call` for `:phase`, `:state`, `:current_actor` still work between turns. Delay is configurable (MVP: `0` ms).

### Decision: Runtime PID resolution strategy

| Option | Tradeoff | Decision |
|--------|----------|----------|
| Use existing `RuntimeSupervisor.runtime_pid/2` | Already implemented, tested, handles `:dm` and `{:player, id}` | ✅ Chosen |
| Register each runtime in Registry | Extra infrastructure, duplicate of what `which_children` already does | ❌ Rejected |

**Rationale**: Director already stores `supervisor_pid`. The `runtime_pid/2` function is the natural entry point — no new infrastructure needed.

### Decision: Director naming and lookup

| Option | Tradeoff | Decision |
|--------|----------|----------|
| `{:via, Registry, {Dragonias.SessionRegistry, session_id}}` | Clean lookup by session_id, standard OTP pattern | ✅ Chosen |
| Store pid in ETS | Manual lifecycle management, non-OTP | ❌ Rejected |
| Store pid in Agent | Single point of failure if Agent dies | ❌ Rejected |

**Rationale**: Registry is the OTP-standard way to name processes. LiveView and tests can find a Director by session_id via `Registry.lookup/2`.

### Decision: Error recovery — retry-once-then-skip

| Option | Tradeoff | Decision |
|--------|----------|----------|
| Retry once, then skip actor with error event | Simple, keeps the loop alive, broadcasts failure | ✅ Chosen |
| Retry N times with exponential backoff | Complex, stalls the loop for other actors | ❌ Rejected |
| Crash the Director | Nuclear, kills entire session | ❌ Rejected |

**Rationale**: MVP can tolerate a skipped turn. The `:turn_failed` PubSub event makes the failure visible. The loop continues to the next actor.

### Decision: Prompt architecture — runtime-owned assembly

| Option | Tradeoff | Decision |
|--------|----------|----------|
| Runtime builds prompt from its own private_facts + Director-provided shared context | Private data never leaves the runtime process | ✅ Chosen |
| Director builds prompts and sends to runtimes | Director would see private facts — breaks isolation boundary | ❌ Rejected |

**Rationale**: The existing visibility model keeps private facts inside each runtime. The Director provides only shared context (`shared_facts`, `scenario`, `turn_history`). Each runtime assembles its own prompt.

## Data Flow

```
SetupLive                    Director (GenServer)
  │                              │
  │─ start_link(named) ────────→ │ :setup
  │─ start_session ────────────→ │ :initiative
  │─ request_initiative ───────→ │ :active_combat
  │─ start_loop ───────────────→ │ schedule :run_turn
  │                              │
  │                        ┌─────┴──────┐
  │                        │ handle_info │ :run_turn
  │                        └─────┬──────┘
  │                              │
  │          resolve actor → RuntimeSupervisor.runtime_pid(sup, :dm)
  │                              │
  │              build context ──┤ {shared_facts, scenario, turn_history}
  │                              │
  │                runtime.take_turn(pid, context)
  │                              │
  │            ┌─────────────────┤ (inside runtime)
  │            │ assemble prompt │ private_facts + context + schema
  │            │ llm.complete    │
  │            │ validate+repair │
  │            └─────────────────┤
  │                              │
  │              {:ok, envelope} │
  │                              │
  │         apply state_updates  │ → State.apply_updates/2
  │         advance turn index   │
  │         publish PubSub event │ → {:session_event, %{type: :turn_completed}}
  │         schedule next turn   │ → Process.send_after(self, :run_turn, delay)
  │                              │
  SpectatorLive ◄── PubSub ◄────┘
```

## File Changes

| File | Action | Description |
|------|--------|-------------|
| `lib/dragonias/session/runtime.ex` | Modify | Add `take_turn/2` callback + `@optional_callbacks` for backward compat |
| `lib/dragonias/session/runtime/dm_runtime.ex` | Modify | Add `personality`, `scenario` fields; implement `take_turn/2` with DM prompt builder |
| `lib/dragonias/session/runtime/player_runtime.ex` | Modify | Add `personality`, `scenario`, `character_name` fields; implement `take_turn/2` with player prompt builder |
| `lib/dragonias/session/director.ex` | Modify | Add `start_loop/1`, `stop_loop/1`, `pause_loop/1` API; `handle_info(:run_turn, ...)` loop; `loop_active` flag; Registry naming; apply state_updates; resolve runtime PIDs |
| `lib/dragonias/session/state.ex` | Modify | Add `apply_updates/2` to process `state_updates` from ActionEnvelope |
| `lib/dragonias_web/live/setup_live.ex` | Create | Setup LiveView with form for scenario, DM style, player characters |
| `lib/dragonias_web/router.ex` | Modify | Add `live "/sessions/new", SetupLive` route |
| `lib/dragonias/application.ex` | Modify | Add `DynamicSupervisor` + `Registry` to supervision tree |
| `lib/dragonias/session/session_supervisor.ex` | Create | Thin wrapper to start Director under DynamicSupervisor with Registry name |
| `test/dragonias/session/runtime_test.exs` | Modify | Add `take_turn/2` tests for both runtimes with Mox |
| `test/dragonias/session/director_test.exs` | Modify | Add game loop tests (auto-advance, pause, resume, error recovery) |
| `test/dragonias/session/state_test.exs` | Modify | Add `apply_updates/2` tests |
| `test/dragonias_web/live/setup_live_test.exs` | Create | Form rendering, submission, redirect tests |

## Interfaces / Contracts

### Runtime behaviour — new callback

```elixir
# lib/dragonias/session/runtime.ex
@callback take_turn(pid(), context()) :: {:ok, ActionEnvelope.t()} | {:error, term()}
@type context :: %{
  shared_facts: [fact()],
  scenario: String.t(),
  turn_history: [map()],
  actor_role: :dm | :player
}

@optional_callbacks [take_turn: 2]
```

### State.apply_updates/2

```elixir
# lib/dragonias/session/state.ex
@spec apply_updates(t(), [map()]) :: t()
def apply_updates(%__MODULE__{} = state, updates) when is_list(updates)
```

Each update map: `%{scope: "shared" | "dm" | "player:<id>", op: "append_fact", key: String.t(), value: String.t()}`

Supported ops for MVP: `"append_fact"` — creates a new `%{id: <key>, text: <value>}` fact in the specified scope. If scope is `"shared"`, adds to `shared_facts`. If `"dm"`, adds to `dm_private_facts`. If `"player:<id>"`, adds to that player's private facts. Unknown scopes/ops are silently skipped.

### Director struct additions

```elixir
defstruct [
  # ... existing fields ...
  loop_active: false,
  loop_delay: 0,
  turn_history: []
]
```

### Session Supervisor

```elixir
# lib/dragonias/session/session_supervisor.ex
def start_session(opts) :: {:ok, pid} | {:error, term()}
# Starts Director under DynamicSupervisor with Registry name
# opts: [session_id, dm_id, player_ids, seed, llm_client, scenario, dm_personality, player_configs]
```

## Testing Strategy

| Layer | What to Test | Approach |
|-------|-------------|----------|
| Unit | `State.apply_updates/2` — shared, dm, player scopes; unknown ops skipped | Direct function calls, assert state mutations |
| Unit | `DmRuntime.take_turn/2` — prompt assembly, LLM call, validation | `start_supervised!` runtime with `ClientMock`; `expect` LLM response; assert `ActionEnvelope` returned |
| Unit | `PlayerRuntime.take_turn/2` — same as DM but player prompt | Same pattern as DM test |
| Unit | Director `handle_info(:run_turn, ...)` — happy path | `start_supervised!` director; stub runtime `take_turn` via Mox or direct runtime mock; assert turn advances, PubSub fires |
| Unit | Director loop — error recovery | Mock `take_turn` to return `{:error, ...}`; assert retry, then skip, `:turn_failed` event, loop continues |
| Unit | Director loop — pause/resume/stop | Assert `pause_loop` stops scheduling, `start_loop` resumes, `stop_loop` halts permanently |
| Integration | Full loop cycle through 3 actors | Wire real runtimes with `ClientMock`; verify 3 turns complete, state updates applied, all PubSub events emitted |
| E2E | Setup LiveView — form render, submit, redirect | `LiveViewTest.mount/2`; assert form fields present; `render_submit` with params; assert redirect to `/sessions/:id` |
| E2E | Setup LiveView — Director started and registered | After submit, `Registry.lookup` confirms Director is alive and reachable |
| Regression | All 70 existing tests pass | `mix test` — changes are additive, no breaking modifications |

## Migration / Rollout

No migration required. All changes are additive:
- `take_turn/2` is an `@optional_callbacks` — existing modules that don't implement it still compile
- Director game loop is opt-in via `start_loop/1` — manual `submit_action` API still works
- Setup LiveView is a new route — no existing routes changed
- DynamicSupervisor + Registry are new children in application supervision tree

## Open Questions

- [ ] Should `turn_history` be capped at N entries to prevent context window explosion? (Proposal says "future change" — defer for MVP)
- [ ] What delay between turns for MVP? (Defaulting to `0` ms for testability; configurable per-session)
