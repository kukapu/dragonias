# Design: AI D&D Session MVP

## Technical Approach

Build one supervised Phoenix session slice around an authoritative `Dragonias.Session.Director` GenServer. The Director coordinates phases, message routing, initiative, schema validation outcomes, and deterministic dice only. Narrative decisions stay inside LLM-backed DM/player runtimes invoked through `Dragonias.LLM.OpenRouterClient` via Req. Private memory is isolated per actor; LiveView reads a viewer-safe projection only.

## Architecture Decisions

| Decision | Options | Tradeoff | Choice |
|---|---|---|---|
| Session topology | Director only / Director + per-actor runtimes | Director-only is simpler but leaks responsibilities; per-actor runtime adds processes but preserves boundaries | Director + DM/player runtime processes |
| Provider boundary | Call OpenRouter directly in Director / adapter module | Direct calls couple orchestration to transport | `Dragonias.LLM.OpenRouterClient` + schema/repair layer |
| State isolation | One state bag / shared + private stores | One bag is simpler but unsafe | Separate shared session state, DM private state, per-player private state |
| UI model | LiveView reads raw state / projection model | Raw state risks leaks | Director publishes viewer projection derived only from shared state |

**Rationale**: This keeps the Director a mediator, makes private-context leaks structurally harder, and leaves room for later richer agents or context compression without rewriting orchestration.

## Data Flow

```text
LiveView -> Director.start_session
Director -> DMRuntime / PlayerRuntime (turn packet)
Runtime -> OpenRouterClient -> OpenRouter
Runtime -> ContractValidator
Runtime -> Director (valid action envelope)
Director -> Dice / Router / State reducers
Director -> Projection + PubSub
Projection -> SpectatorLive
```

Sequence (turn + dice):

```text
Director -> ActiveRuntime: take_turn(packet)
ActiveRuntime -> Director: action{requests:[roll_dice]}
Director -> Dice: roll(formula, seed)
Dice -> Director: result
Director -> ActiveRuntime: request_result(result)
ActiveRuntime -> Director: action{state_updates, messages}
Director -> StateStore/Projection: apply
Director -> NextRuntime: next packet
```

## File Changes

| File | Action | Description |
|------|--------|-------------|
| `lib/dragonias/session/director.ex` | Create | Session GenServer, phase machine, routing, initiative, dice coordination |
| `lib/dragonias/session/state.ex` | Create | Shared session structs and reducers |
| `lib/dragonias/session/projection.ex` | Create | Viewer-safe projection from shared state |
| `lib/dragonias/session/dice.ex` | Create | Deterministic dice helpers and initiative rolls |
| `lib/dragonias/session/runtime_supervisor.ex` | Create | Supervises DM/player runtimes per session |
| `lib/dragonias/session/runtime.ex` | Create | Common runtime behaviour for DM/player actors |
| `lib/dragonias/session/runtime/dm_runtime.ex` | Create | DM private context and turn invocation |
| `lib/dragonias/session/runtime/player_runtime.ex` | Create | Player private context and turn invocation |
| `lib/dragonias/llm/open_router_client.ex` | Create | Req/OpenRouter transport boundary |
| `lib/dragonias/llm/contracts.ex` | Create | JSON schema registry and typed envelopes |
| `lib/dragonias/llm/validator.ex` | Create | Schema validation and repair loop |
| `lib/dragonias_web/live/spectator_live.ex` | Create | Spectator feed UI subscribing through PubSub |

## Interfaces / Contracts

```elixir
defmodule Dragonias.LLM.ActionEnvelope do
  @type t :: %{
    actor_id: String.t(),
    intent: String.t(),
    spoken_text: String.t(),
    reasoning_summary: String.t(),
    state_updates: [map()],
    requests: [map()]
  }
end
```

Validation strategy: define JSON Schemas in `Dragonias.LLM.Contracts`; validate every runtime response before Director consumption; on failure, issue bounded repair prompts (max 2 retries), then mark actor turn failed with a structured error event.

State model:
- **Shared**: phase, initiative order, revealed scene facts, public transcript, outstanding deterministic requests.
- **Private DM**: hidden lore, hidden stats, unrevealed consequences.
- **Private Player**: goals, suspicions, secret inventory/knowledge, personal memory summary.
- **Projection**: current scene, active turn, recent revealed events, public rolls, status badges.

## Testing Strategy

| Layer | What to Test | Approach |
|-------|-------------|----------|
| Unit | reducers, dice, schema gates | ExUnit table-style tests |
| Integration | Director + runtimes + PubSub | supervised process tests with mocked OpenRouter client |
| Integration | Spectator LiveView updates | `Phoenix.LiveViewTest` against projection events |

## Migration / Rollout

No migration required. MVP remains in-memory and single-session.

## Open Questions

- [ ] Use `ExJsonSchema` vs embedded schema checks for MVP validation.
- [ ] Whether player runtimes should be long-lived GenServers immediately or start as lightweight task-backed wrappers behind the same behaviour.
