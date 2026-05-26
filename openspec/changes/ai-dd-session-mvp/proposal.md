# Proposal: AI D&D Session MVP

## Intent

Build the first end-to-end slice of an autonomous D&D-style session where AI DM and player agents can play a single session by themselves while a Director only coordinates flow, routing, initiative, and deterministic mechanics.

## Scope

### In Scope
- Single-session orchestration with one Director process, one DM agent, and 2-3 player agents.
- Strict JSON-only DM/player contracts, schema validation, retry/repair on invalid output, and Director-mediated deterministic requests.
- Faithful initiative setup from d20 rolls, turn order progression, and per-actor private/shared state separation.
- Viewer-safe session projection for current scene, active turn, rolls, and revealed events.

### Out of Scope
- Narrative autonomy for the Director, broad rules simulation, campaign persistence, or long-term storage.
- Model selection policy, multiplayer humans, rich UI, distributed execution, or multi-session coordination.

## Capabilities

### New Capabilities
- `session-orchestration`: Director-owned phase machine, routing, initiative, turn loop, and deterministic request handling.
- `agent-json-contracts`: JSON schemas for DM/player outputs, request envelopes, validation, and retry/repair behavior.
- `private-knowledge-boundaries`: Separation of shared session state, DM-private state, and per-player private memory.
- `session-spectator-projection`: Viewer-safe projection of revealed state, rolls, and active turn.

### Modified Capabilities
- None.

## Approach

Use a single authoritative Director session process with narrow responsibilities: advance phases, select the next actor, validate JSON, execute deterministic mechanics, update state, and emit public/private events. Push prompt building, OpenRouter-via-Req calls, parsing, and normalization into agent runtime modules so the Director never becomes the hidden storyteller.

## Affected Areas

| Area | Impact | Description |
|------|--------|-------------|
| `openspec/changes/ai-dd-session-mvp/proposal.md` | New | MVP intent, scope, and contract |
| `lib/dragonias/session/*` | New | Director flow, turn loop, state, routing |
| `lib/dragonias/llm/*` | New | Req/OpenRouter boundary, JSON validation, retries |
| `lib/dragonias/session/memory/*` | New | Shared/DM/player memory isolation |
| `lib/dragonias_web/live/*` | New | Spectator-safe projection |

## Risks

| Risk | Likelihood | Mitigation |
|------|------------|------------|
| Private data leaks into shared context | Med | Explicit visibility labels and separate memory stores |
| Invalid JSON stalls turns | High | Schema validation, repair prompts, bounded retries |
| Director drifts into narrative control | Med | Restrict Director to workflow + deterministic mechanics |
| Crash loses session progress | Med | Keep MVP single-session and add snapshots later |

## Rollback Plan

Revert the new session orchestration, LLM boundary, memory isolation, and spectator modules as one slice; the repo is greenfield, so rollback is removal of this capability set.

## Dependencies

- Phoenix/LiveView scaffold availability
- Req-based OpenRouter adapter

## Success Criteria

- [ ] A single autonomous session can start, establish initiative, and advance turns without freeform control flow.
- [ ] DM and players communicate only through valid JSON or bounded repair retries.
- [ ] Shared viewer state never exposes DM-private or player-private knowledge.
- [ ] Initiative, dice requests, and turn handling feel D&D-like and deterministic where required.
