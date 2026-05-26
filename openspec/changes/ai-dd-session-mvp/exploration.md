## Exploration: ai-dd-session-mvp

### Current State
The repository is greenfield. The only concrete project artifact is `openspec/config.yaml`, which establishes a planned Elixir/Phoenix/LiveView stack, Req for OpenRouter HTTP calls, GenServers for Director/DM/Players, PubSub for realtime coordination, and no database for the MVP. There is no application code yet, so orchestration, contracts, and state boundaries are still open design decisions.

### Affected Areas
- `openspec/config.yaml` — defines the planned runtime, transport, and testing constraints for the MVP.
- `openspec/changes/ai-dd-session-mvp/exploration.md` — captures the recommended orchestration model and MVP slice for downstream proposal/spec/design phases.
- `lib/dragonias/session/*` — likely home for session/domain orchestration once implementation starts.
- `lib/dragonias/llm/*` — likely boundary for OpenRouter/Req calls, schema validation, retries, and parsing.
- `lib/dragonias_web/live/*` — likely LiveView projection layer for viewer-visible session state.

### Approaches
1. **Single Director GenServer as authoritative session coordinator** — One session process owns turn progression, message routing, dice requests, initiative, and the public event log; DM and players are invoked as stateless LLM turns behind adapter modules.
   - Pros: Small MVP surface, simple supervision, easy to reason about turn ordering, clear boundary that Director coordinates but does not decide fiction.
   - Cons: Director can become a god object if prompt assembly, validation, retries, and private memory are not pushed into separate modules.
   - Effort: Medium

2. **Director plus dedicated per-agent GenServers** — A session Director coordinates, but each DM/player process owns its private context window, pending actions, and LLM invocation lifecycle.
   - Pros: Strong isolation for private knowledge, closer fit to "independent agents", easier future extension to interrupts, timeouts, and richer observability.
   - Cons: More concurrency complexity, more message contracts, harder failure recovery for the MVP.
   - Effort: High

3. **Event-driven workflow with PubSub as primary backbone** — Agents publish and subscribe to domain events, with the Director mainly emitting and reacting to events.
   - Pros: Loose coupling, strong audit trail, scalable toward multi-session or distributed execution.
   - Cons: Too indirect for first implementation, harder to enforce strict turn sequencing and private visibility without a stronger central orchestrator.
   - Effort: High

### Recommendation
Start with **Approach 1**, but implement it with strict internal boundaries so it can evolve toward Approach 2 without a rewrite. The Director should be the authoritative **workflow coordinator** for one session: it advances phases, asks the next actor to respond, validates JSON payloads, performs dice rolls when requested, computes initiative order from d20 rolls, updates shared state, and emits public/private events. It MUST NOT invent narrative outcomes, reinterpret rules beyond deterministic mechanical helpers, or choose actions for the DM/players.

Recommended internal boundaries:
- **Director session process**: owns phase machine, turn order, shared scene state, public transcript, and routing.
- **Agent runtime modules**: build prompts, call OpenRouter via Req, validate JSON, normalize errors.
- **Private state stores (in-memory per actor)**: each player keeps secrets, goals, inventory nuances, and compressed personal memory separate from shared state.
- **DM private state**: hidden encounter notes, unrevealed facts, and authoritative interpretation context.
- **Shared projection**: only viewer-safe events and revealed facts flow into LiveView.

JSON contract boundary recommendation:
- Every agent output MUST include `type`, `intent`, `spoken_text`, `reasoning_summary`, `state_updates`, and `requests` fields.
- `requests` is the only way an agent asks the Director for deterministic work such as `roll_dice`, `advance_combat`, `request_clarification`, or `send_private_message`.
- The Director accepts/rejects requests by schema and current phase, returns deterministic results, and then asks the relevant actor(s) for the next structured response.
- The Director should never consume freeform text as control flow.

State boundary recommendation:
- **Shared state**: scene summary, revealed NPCs, combat order, HP/status if publicly known, transcript of spoken/revealed actions, current phase, outstanding requests.
- **DM private state**: unrevealed lore, monster stats, hidden DCs, future hooks, hidden consequences.
- **Player private state**: internal goals, suspicions, secret inventory/knowledge, compact personal memory.
- **Derived UI state**: LiveView-ready projection generated from shared state only.

Context management recommendation:
- Keep prompts small through layered memory: current turn packet, rolling scene summary, actor-private summary, and compact transcript tail.
- Persist only structured summaries, not raw full transcripts, as primary prompt context.
- Force each turn to emit machine-readable deltas (`new_fact`, `revealed_fact`, `private_note`, `quest_update`) so the system can update memory without re-sending long histories.
- Use phase-specific prompt templates so combat turns, exploration turns, and DM adjudication each receive only relevant context.
- Periodically compress transcript into authoritative summaries owned separately for shared, DM-private, and each player-private view.

MVP minimum slice:
- Single session.
- One Director process controlling a strict turn loop.
- One DM agent plus 2-3 player agents.
- JSON-only agent responses with schema validation and retry-on-invalid-output.
- Director-managed dice rolling and initiative ordering.
- Shared/public transcript plus per-agent private memory separation.
- LiveView spectator screen showing current scene, turn actor, rolls, and revealed narrative.
- Basic failure handling for timeout, invalid JSON, and impossible phase transitions.

### Risks
- The biggest architectural risk is accidental leakage between private and shared context, which would destroy the "independent player knowledge" goal.
- Invalid or partially valid JSON responses can stall the session unless retries and repair prompts are explicit.
- If the Director stores too much domain logic, it will quietly become the hidden game master, violating the user's clarified constraint.
- Context compression may erase critical causal facts unless summaries are structured around facts, intents, and unresolved threads.
- No database in MVP means session recovery after node/process crash will be weak unless event snapshots are introduced later.

### Ready for Proposal
Yes — the change is ready for proposal. The next phase should lock the MVP scope around a single-session Director-centered workflow coordinator, explicit JSON schemas, strict private/shared memory boundaries, and failure handling before any implementation begins.
