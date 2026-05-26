# Exploration: AI D&D Session Loop

## Current State

The codebase has a complete MVP skeleton with 70 passing tests. The Director GenServer (`director.ex`) runs a phase machine (`:setup` → `:initiative` → `:active_combat`) but the turn loop is **entirely manual** — an external caller must invoke `submit_action/2` with a pre-built `ActionEnvelope`. The DM and Player runtimes (`dm_runtime.ex`, `player_runtime.ex`) store private facts and build packets but **never call the LLM**. The `Runtime` behaviour (`runtime.ex`) only declares `put_private_fact/2` and `packet/1`. The LLM seam is fully wired: `OpenRouterClient` (Req-backed), `Contracts` (JSON validation), `Validator` (bounded repair with max 2 retries), and `ActionEnvelope` struct. PubSub events are broadcast for `:session_started`, `:initiative_rolled`, and `:action_processed`. The Spectator LiveView subscribes to PubSub and renders projection events. There is no Setup LiveView — sessions are created programmatically in tests only.

### Key observations from code reading:

1. **Director stores runtime supervisor PID but never uses it to invoke runtimes** — `supervisor_pid` is saved in state but the turn loop just advances the turn index without calling any runtime.
2. **RuntimeSupervisor has `runtime_pid/2`** — can resolve `:dm` or `{:player, id}` to a PID. This is the natural entry point for the Director to call `take_turn`.
3. **Both runtimes store `llm_client` in their struct** but never use it.
4. **The Runtime behaviour has only 2 callbacks** — adding `take_turn/2` is backwards-compatible (new optional callback or required with version bump).
5. **`process_action/2` in Director** currently just increments the turn index and publishes `:action_processed`. It does NOT apply state updates from the envelope.
6. **State updates from envelopes are completely ignored** — `process_action` receives the envelope but discards it (`_envelope`). The `state_updates` field in ActionEnvelope is never applied to State.
7. **No `personality` or `scenario` fields exist** on runtimes or Director — these need to be added for the Setup LiveView and prompt building.
8. **The Director is started via `start_link/1` with keyword opts** — the Setup LiveView will need to call this, get the PID, and store it somewhere (Registry or ETS).
9. **The Director currently links the RuntimeSupervisor directly** — this is fine for single-session but the Director isn't registered under a name.

## Affected Areas

- `lib/dragonias/session/runtime.ex` — Add `take_turn/2` callback to behaviour
- `lib/dragonias/session/runtime/dm_runtime.ex` — Implement `take_turn/2`: build system prompt, call LLM, validate, return ActionEnvelope
- `lib/dragonias/session/runtime/player_runtime.ex` — Implement `take_turn/2`: same pattern with player-specific prompts
- `lib/dragonias/session/director.ex` — Add automatic game loop after action processing, apply state updates from envelopes, register via name for LiveView access
- `lib/dragonias/session/state.ex` — Add `apply_updates/2` to process state_updates from envelopes
- `lib/dragonias_web/live/setup_live.ex` — New Setup LiveView for character configuration
- `lib/dragonias_web/router.ex` — Add route for Setup LiveView
- `test/dragonias/session/runtime_test.exs` — Test take_turn on runtimes
- `test/dragonias/session/director_test.exs` — Test automatic loop
- `test/dragonias_web/live/setup_live_test.exs` — New test file

## Approaches

### 1. `handle_continue` for Async Game Loop

After `request_initiative` succeeds, the Director returns `{:noreply, state, {:continue, :start_game_loop}}`. Each turn is processed in `handle_continue/3`:
- Resolve current actor's runtime PID via `RuntimeSupervisor.runtime_pid/2`
- Call `runtime.take_turn(context)` (synchronous GenServer call to runtime)
- Runtime calls LLM, validates, returns ActionEnvelope
- Director processes envelope, applies state updates, publishes events
- Return `{:noreply, new_state, {:continue, :next_turn}}` to chain to next actor

**Pros:**
- Simple, sequential, no race conditions
- Back-pressure is natural — Director won't overwhelm LLM
- Easy to test with Mox (synchronous)
- No external process management
- `handle_continue` guarantees ordering and doesn't block the GenServer mailbox

**Cons:**
- `handle_continue` chains block the Director GenServer from handling other calls during a turn
- LLM calls can take 5-30 seconds — Director is unresponsive during that window
- Cannot query `phase` or `state` while a turn is processing (call would timeout unless we add a timeout)
- Stacking multiple `handle_continue` is an anti-pattern for long chains (memory)

**Effort:** Medium

### 2. `send_after` for Delayed Turn Processing

After processing an action, the Director sends itself a delayed message: `Process.send_after(self, {:process_turn, actor_id}, 0)`. The `handle_info/2` callback processes each turn:

**Pros:**
- Non-blocking — Director GenServer remains responsive between turns
- Can query state, check phase between turns
- Natural pause point — easy to add delays for spectator UX
- Can cancel pending turns with a reference

**Cons:**
- Need to manage turn scheduling state (pending reference, cancellation)
- Slightly more complex message flow
- Need to ensure turns don't overlap or get out of order

**Effort:** Medium

### 3. `Task.async_stream` for Concurrent Turn Processing (REJECTED)

**Not viable** — turns MUST be sequential (initiative order). Concurrent processing would violate the turn order constraint and create race conditions on shared state.

### 4. Hybrid: `send_after` with Turn Guard (RECOMMENDED)

Use `Process.send_after(self, {:run_turn}, 0)` from the Director to itself. The `handle_info` callback:
1. Resolves current actor from initiative order
2. Looks up runtime PID via RuntimeSupervisor
3. Calls `runtime.take_turn(context)` synchronously (blocks this handle_info only)
4. Processes the ActionEnvelope (apply state updates, resolve requests, publish events)
5. Advances turn index
6. Sends `Process.send_after(self, {:run_turn}, delay)` for next turn

Add a `:loop_active` flag to Director state so the loop can be paused/stopped.

**Pros:**
- Director remains responsive to `GenServer.call` between turns
- Sequential turn processing is guaranteed
- Easy to add inter-turn delays for spectator UX
- Can stop/pause the loop by clearing the flag
- Natural fit for PubSub event flow
- Each turn is a discrete `handle_info` — easy to test in isolation
- `GenServer.call` to runtime is scoped to one turn

**Cons:**
- Need to handle the case where `handle_info {:run_turn}` arrives but loop is stopped
- During a single turn's LLM call, the Director mailbox queues but doesn't block calls (they get processed after the current handle_info)
- Actually: `handle_info` IS synchronous for the GenServer — calls WILL queue during LLM call. BUT calls can still be handled with a timeout.

**Effort:** Medium

### 5. Prompt Engineering Architecture

System prompts must be built inside each runtime. The structure:

**DM System Prompt:**
```
You are the Dungeon Master for a D&D session. You control the world, NPCs, monsters, and narrative.

Setting: {scenario}
Your style: {dm_personality}

## Current Scene
{shared_facts as narrative}

## Your Private Knowledge (other actors cannot see this)
{dm_private_facts}

## Turn Context
Active phase: {phase}
Initiative order: {initiative_order}
It is your turn. Describe the scene, take actions as NPCs/monsters, or advance the narrative.

## Response Format
Respond with a JSON object:
{action_envelope_schema}
```

**Player System Prompt:**
```
You are {character_name}, a {character_role} in a D&D session.

## Your Goals
{player_private_facts — goals, secrets}

## What You Know (public information)
{shared_facts}

## Current Situation
Phase: {phase}
Initiative order: {initiative_order}
It is your turn. Take an action as your character.

## Response Format
{action_envelope_schema}
```

**Pros:**
- Private facts stay inside each runtime — Director never sees them
- Shared facts give everyone the same scene awareness
- Schema is included in prompt to reduce validation failures
- Character identity is baked into player prompts

**Cons:**
- Context window grows with shared_facts — need trimming strategy
- LLM may leak private knowledge despite prompt instructions (fundamental LLM limitation)
- Prompt quality directly affects session quality

**Effort:** Medium

### 6. Error Recovery When LLM Call Fails Mid-Loop

When `take_turn` fails (LLM timeout, validation exhausted, network error):

**Option A: Skip the actor, advance turn**
- Publish a `{:turn_failed, actor_id, reason}` event
- Move to next actor in initiative
- Simple, keeps the game moving
- Risk: DM failure means no scene narration

**Option B: Retry with exponential backoff**
- Retry the same actor up to N times with increasing delay
- Risk: can stall the loop indefinitely
- Better for transient network errors

**Option C: Hybrid — retry once, then skip**
- Retry once after short delay
- If still fails, skip and publish failure event
- Best balance of resilience and forward progress

**Recommendation: Option C** — retry once (same `handle_info` with a counter), then skip with event.

## Recommendation

**Use the Hybrid `send_after` approach (#4)** for the game loop, combined with **prompt architecture (#5)** and **hybrid error recovery (#6, Option C)**.

Rationale:
- The Director MUST remain responsive to queries while turns process — `send_after` achieves this between turns
- During a single LLM call, the Director will be briefly unresponsive (acceptable for 5-30s), but `handle_info` processing is still sequential and safe
- This pattern is idiomatic Elixir for "process one item, schedule the next"
- The loop can be controlled (pause/stop) via a `:loop_active` flag
- Error recovery is bounded and the game keeps moving

### Specific recommendations for adding `take_turn`:

1. **Add `take_turn/2` as a NEW callback** to `Dragonias.Session.Runtime` behaviour — this is additive, existing callbacks remain unchanged, all 70 tests pass
2. **Both runtimes implement it** — builds prompt from internal state + provided context, calls `llm_client.complete/1`, validates via `Validator.validate_and_repair/3`, returns `{:ok, ActionEnvelope.t()}` or `{:error, term()}`
3. **Director needs new fields**: `:loop_active` (boolean), `:scenario` (string), `:actor_configs` (map of personality/name per actor), `:turn_history` (list for context window management)
4. **State needs `apply_updates/2`** — processes the `state_updates` list from ActionEnvelope, handling `:append_fact`, `:reveal_fact`, etc.
5. **Director needs a Registry** — so the Setup LiveView can find the Director by session_id. Add `{:via, Registry, {Dragonias.Session.Registry, session_id}}` as the name.
6. **Setup LiveView** collects config, starts Director via `DynamicSupervisor`, redirects to SpectatorLive

## Risks

- **Context window explosion**: Each turn adds shared_facts. After 20+ turns, prompts may exceed model limits. Mitigation: summarize old facts after N turns (out of scope for this change, but the architecture should allow it).
- **LLM hallucination leaking private knowledge**: A player runtime might "invent" knowledge it shouldn't have. Mitigation: the projection and state isolation prevent STRUCTURAL leaks, but the LLM could still narrate knowing things it shouldn't. Prompt engineering helps but doesn't eliminate this.
- **Director unresponsive during LLM calls**: A single `handle_info {:run_turn}` call blocks for the LLM response duration. Mitigation: acceptable for MVP; for production, move LLM calls to a Task and use `handle_info {:turn_result, ...}` callback.
- **Race condition if Director crashes mid-loop**: The RuntimeSupervisor and all runtimes die with it. Mitigation: MVP is single-session and ephemeral; persistence is a future change.
- **Breaking existing tests**: Adding `take_turn` to the Runtime behaviour means existing runtimes must implement it. Tests that start runtimes via `start_supervised` must be updated if the callback is required. Mitigation: make it an optional callback or ensure all implementations are added atomically.
- **Setup LiveView needs a way to store the Director PID**: Without a Registry, the LiveView can't find the Director after redirect. Mitigation: register Director under a Registry at start_link.
- **`process_action` currently ignores the envelope's `state_updates`**: Fixing this is a prerequisite for the loop — without applying state updates, the scene never evolves.

## Ready for Proposal

**Yes.** The codebase is well-structured and the changes are clearly delineated. The orchestrator should tell the user:

1. This change adds the autonomous game loop that makes sessions self-running
2. Three main work streams: (a) `take_turn` on runtimes, (b) auto-loop on Director, (c) Setup LiveView
3. The MVP's manual API will still work (backward compatible) — the loop is additive
4. A Director Registry is needed for the Setup LiveView to find sessions
5. State updates from ActionEnvelope must actually be applied (currently ignored)
6. Prompt engineering quality will directly affect session quality — start simple, iterate
