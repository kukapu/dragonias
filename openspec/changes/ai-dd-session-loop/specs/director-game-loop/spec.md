# Director Game Loop Specification

## Purpose

Defines how the Director automatically advances turns, applies state updates, publishes events, and handles failures without external callers.

## Requirements

### Requirement: Automatic turn advancement

After initiative is established, the Director MUST automatically cycle through actors using `Process.send_after/3`. Each `handle_info({:run_turn}, state)` MUST: resolve the current actor, look up its runtime PID, call `take_turn/2`, process the resulting ActionEnvelope, advance the turn index, and schedule the next turn.

#### Scenario: Full loop cycle

- GIVEN the Director is in `:active_combat` phase with initiative order `[dm, p1, p2]`
- WHEN the loop is started
- THEN the Director MUST call `take_turn` on the DM runtime
- AND process the resulting ActionEnvelope
- AND advance to player 1, then player 2, then back to DM

#### Scenario: Loop respects initiative order

- GIVEN initiative order is `[p2, dm, p1]`
- WHEN turns cycle
- THEN the order of `take_turn` calls MUST be p2 → dm → p1 → p2

### Requirement: State updates applied

The Director MUST apply `state_updates` from each ActionEnvelope to the session State before advancing. The State module MUST expose `apply_updates/2` that handles at minimum: `:append_fact` (add shared fact), `:reveal_fact` (move private to shared), and `:add_private_fact` (add to actor's private store).

#### Scenario: Append shared fact

- GIVEN an envelope with `state_updates: [%{op: :append_fact, text: "The door opens"}]`
- WHEN the Director processes the envelope
- THEN a new shared fact MUST appear in the State's shared_facts

#### Scenario: Reveal private fact

- GIVEN a private fact with id `"secret-1"` exists in DM-private state
- AND an envelope contains `state_updates: [%{op: :reveal_fact, fact_id: "secret-1", scope: :dm}]`
- WHEN the Director applies updates
- THEN the fact MUST move from DM-private to shared_facts

### Requirement: PubSub events per turn

The Director MUST publish a `:turn_completed` event via PubSub after each successfully processed turn, containing `actor_id`, `spoken_text`, and a spectator-safe summary. It MUST also publish `:turn_failed` on failure.

#### Scenario: Successful turn event

- GIVEN a turn produces an ActionEnvelope with `spoken_text: "I attack the goblin"`
- WHEN the Director processes it
- THEN a PubSub event `{:session_event, %{type: :turn_completed, actor_id: ..., spoken_text: ...}}` MUST be broadcast

#### Scenario: Failed turn event

- GIVEN a runtime's `take_turn` returns `{:error, reason}`
- WHEN the Director handles the failure
- THEN a PubSub event `{:session_event, %{type: :turn_failed, actor_id: ..., reason: ...}}` MUST be broadcast
- AND the Director MUST advance to the next actor

### Requirement: Loop control

The Director MUST support starting, stopping, and pausing the game loop. The loop MUST NOT schedule the next turn when stopped or paused.

#### Scenario: Start loop after initiative

- GIVEN the Director completes initiative
- WHEN the loop is started
- THEN `loop_active` MUST be `true` and the first `{:run_turn}` message MUST be scheduled

#### Scenario: Stop loop

- GIVEN the loop is active
- WHEN `stop_loop/1` is called
- THEN `loop_active` MUST be `false` and no further `{:run_turn}` messages MUST be scheduled

#### Scenario: Late message after stop

- GIVEN the loop is stopped but a `{:run_turn}` message is in the mailbox
- WHEN `handle_info({:run_turn}, state)` fires
- THEN the Director MUST discard it without processing

### Requirement: Graceful LLM failure handling

When `take_turn` returns an error, the Director MUST retry once after a short delay. If the retry also fails, the Director MUST skip the actor and continue the loop.

#### Scenario: Single retry on failure

- GIVEN `take_turn` returns `{:error, :timeout}`
- WHEN the Director handles the failure
- THEN it MUST retry the same actor once
- AND if the retry fails, publish `:turn_failed` and advance

#### Scenario: Loop continues after failure

- GIVEN an actor's turn fails after retry
- WHEN the failure is handled
- THEN the Director MUST advance to the next actor in initiative order
- AND the loop MUST NOT stop

### Requirement: Director stays responsive

The Director MUST use `send_after` (not `handle_continue`) so it remains responsive to `GenServer.call` queries between turns. During a single LLM call within `handle_info`, calls MAY queue but MUST NOT be lost.

#### Scenario: Query state during loop

- GIVEN the loop is active and a turn is being processed
- WHEN `GenServer.call(pid, :phase)` is made between turns
- THEN it MUST return the current phase successfully
