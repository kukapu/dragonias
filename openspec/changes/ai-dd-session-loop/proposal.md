# Proposal: AI D&D Session Loop

## Intent

The MVP skeleton has a manual turn API (external callers submit pre-built `ActionEnvelope`s), runtimes that never call the LLM, and no way to start sessions from the browser. This change wires the three missing pieces: LLM-backed autonomous turns, an automatic game loop on the Director, and a Setup LiveView to configure and launch sessions — turning the skeleton into a self-running AI D&D session.

## Scope

### In Scope
- **`take_turn/2` on Runtime behaviour** — new callback; DmRuntime and PlayerRuntime build prompts from private/shared facts, call LLM via `llm_client`, validate with `Validator.validate_and_repair/3`, return `ActionEnvelope`
- **Automatic game loop on Director** — `send_after`-based turn cycling after initiative; Director resolves current actor, calls runtime, processes envelope, applies `state_updates`, advances turn, schedules next; `:loop_active` flag for pause/stop
- **`State.apply_updates/2`** — processes `state_updates` from ActionEnvelope (append fact, reveal fact to shared)
- **Director Registry** — register Director under `{:via, Registry, {Dragonias.Session.Registry, session_id}}` so LiveView can find it
- **Setup LiveView** — form to configure: scenario text, DM personality, player character names/roles; starts Director via `DynamicSupervisor`, redirects to SpectatorLive

### Out of Scope
- Director calling LLM directly (Option B from exploration)
- Context compression / summarization (future change)
- Image generation
- Human player input (all actors are LLM-driven)
- Multi-session management UI
- Inter-turn delays for spectator pacing

## Capabilities

### New Capabilities
- `runtime-take-turn`: LLM-backed turn generation on DmRuntime and PlayerRuntime — prompt building, LLM call, validation, ActionEnvelope return
- `director-game-loop`: Automatic `send_after`-based turn cycling on Director — actor resolution, turn processing, state application, loop control
- `session-setup-ui`: Setup LiveView for configuring and launching sessions — form fields, Director startup, redirect to spectator

### Modified Capabilities
- None (no existing specs in `openspec/specs/`)

## Approach

Three additive work streams, all backward-compatible (manual `submit_action/2` API continues to work):

1. **Runtime `take_turn`**: Add `take_turn(pid, context)` callback to `Runtime` behaviour. Both runtimes implement it: build system prompt from personality/scenario/private+shared facts + JSON schema, call `llm_client.complete/1`, parse response, validate via `Validator.validate_and_repair/3`, return `{:ok, %ActionEnvelope{}}` or `{:error, term()}`. New fields on runtime structs: `:personality`, `:scenario`.

2. **Director auto-loop**: After `request_initiative` transitions to `:active_combat`, schedule first `{:run_turn}` via `Process.send_after`. `handle_info({:run_turn}, state)` resolves current actor from initiative order, looks up runtime PID via `RuntimeSupervisor.runtime_pid/2`, calls `take_turn`, processes envelope (`State.apply_updates/2` on `state_updates`, resolve `requests` via Dice, publish PubSub events), advances turn index, schedules next `{:run_turn}`. Error recovery: retry once, then skip with `{:turn_failed, actor_id, reason}` event.

3. **Setup LiveView**: New `/sessions/new` route. Form collects scenario, DM personality, player configs (name + role). On submit: start Director under `DynamicSupervisor` with Registry name, call `start_session` + `request_initiative` (which triggers auto-loop), redirect to `/sessions/:session_id` (SpectatorLive).

## Affected Areas

| Area | Impact | Description |
|------|--------|-------------|
| `lib/dragonias/session/runtime.ex` | Modified | Add `take_turn/2` callback to behaviour |
| `lib/dragonias/session/runtime/dm_runtime.ex` | Modified | Implement `take_turn/2`, add `:personality`, `:scenario` fields |
| `lib/dragonias/session/runtime/player_runtime.ex` | Modified | Implement `take_turn/2`, add `:character_name`, `:character_role` fields |
| `lib/dragonias/session/director.ex` | Modified | Add game loop (`handle_info {:run_turn}`), Registry registration, `State.apply_updates`, new fields |
| `lib/dragonias/session/state.ex` | Modified | Add `apply_updates/2` |
| `lib/dragonias/session/runtime_supervisor.ex` | Modified | Pass `:personality`, `:scenario`, `:character_name`, `:character_role` to runtimes |
| `lib/dragonias_web/live/setup_live.ex` | New | Setup LiveView |
| `lib/dragonias_web/router.ex` | Modified | Add `/sessions/new` route |
| `lib/dragonias/application.ex` | Modified | Add `Registry` and `DynamicSupervisor` to supervision tree |
| `test/dragonias/session/runtime_test.exs` | Modified | Test `take_turn` on both runtimes |
| `test/dragonias/session/director_test.exs` | Modified | Test automatic loop |
| `test/dragonias_web/live/setup_live_test.exs` | New | Test Setup LiveView |

## Risks

| Risk | Likelihood | Mitigation |
|------|------------|------------|
| Breaking existing 70 tests | Low | Changes are additive; `take_turn` is a new callback, existing callbacks unchanged; manual API untouched |
| LLM hallucination leaking private knowledge | Medium | Structural isolation (private facts never shared cross-runtime); prompt instructions reinforce boundaries |
| Context window explosion after 20+ turns | Medium | Out of scope for this change; architecture allows future summarization pass |
| Director unresponsive during single LLM call (5-30s) | High | Acceptable for MVP; GenServer calls queue and process after `handle_info` completes |
| `process_action` currently ignores `state_updates` | High | Fixing is a prerequisite — scene never evolves without it |

## Rollback Plan

All changes are additive to the existing manual API. Rollback = remove the three new features:
1. Remove `handle_info {:run_turn}` from Director and `:loop_active` flag
2. Remove `take_turn/2` from Runtime behaviour and implementations
3. Remove Setup LiveView and route
4. Remove Registry + DynamicSupervisor from application tree
No existing code depends on these additions, so removal is clean.

## Dependencies

- OpenRouter API key configured in runtime env (`:open_router_api_key`)
- `Dragonias.LLM.Client` behaviour implementor (existing `OpenRouterClient`)
- `Dragonias.LLM.Validator.validate_and_repair/3` (existing)
- `Dragonias.LLM.Contracts.validate_turn/2` (existing)

## Success Criteria

- [ ] `take_turn/2` on both runtimes returns valid `ActionEnvelope` with test double LLM client
- [ ] Director auto-loop cycles through initiative order without manual intervention
- [ ] `state_updates` from envelopes are applied to shared state
- [ ] Setup LiveView configures session, starts Director, redirects to spectator
- [ ] SpectatorLive shows auto-generated turn events in real-time
- [ ] All existing 70 tests continue to pass unchanged
- [ ] Director registered via Registry and queryable by session_id
