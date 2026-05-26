# Tasks: AI D&D Session MVP

## Phase 1: Scaffold & test harness

- [x] 1.1 Scaffold Phoenix + LiveView app skeleton (`mix.exs`, `lib/dragonias/application.ex`, `lib/dragonias_web/*`) with Req and PubSub wired for MVP runtime boundaries.
- [x] 1.2 Add test support and Mox-style OpenRouter seam (`test/test_helper.exs`, `test/support/*`, `config/test.exs`) so strict TDD can mock LLM transport first.
- [x] 1.3 RED: write failing scaffold smoke tests for app boot, PubSub availability, and LiveView test support in `test/dragonias/application_test.exs`.
- [x] 1.4 GREEN/REFACTOR: make scaffold smoke tests pass and normalize project structure for later session modules.

## Phase 2: Domain state, contracts, and isolation

- [x] 2.1 RED: write failing reducer/visibility tests for shared, DM-private, and per-player state in `test/dragonias/session/state_test.exs`.
- [x] 2.2 GREEN: implement `lib/dragonias/session/state.ex` with session structs, reveal transitions, and packet filtering helpers.
- [x] 2.3 RED: write failing deterministic dice and initiative tests in `test/dragonias/session/dice_test.exs` for setup and invalid-phase requests.
- [x] 2.4 GREEN: implement `lib/dragonias/session/dice.ex` for seeded d20 rolls, initiative ordering, and allowed request checks.
- [x] 2.5 RED: write failing schema-envelope tests in `test/dragonias/llm/contracts_test.exs` covering valid turn envelopes and malformed payloads.
- [x] 2.6 GREEN: implement `lib/dragonias/llm/contracts.ex` with DM/player JSON schemas and typed action envelopes.

## Phase 3: LLM adapter and runtime boundaries

- [x] 3.1 RED: write failing OpenRouter adapter tests in `test/dragonias/llm/open_router_client_test.exs` for request mapping, retries, and transport errors.
- [x] 3.2 GREEN: implement `lib/dragonias/llm/open_router_client.ex` on Req behind a behaviour-driven client seam.
- [x] 3.3 RED: write failing validator tests in `test/dragonias/llm/validator_test.exs` for repair loop, retry cap, and structured failure events.
- [x] 3.4 GREEN: implement `lib/dragonias/llm/validator.ex` to parse JSON, validate schemas, and perform bounded repair.
- [x] 3.5 RED: write failing runtime boundary tests in `test/dragonias/session/runtime_test.exs` proving DM/player packets only receive allowed scopes.
- [x] 3.6 GREEN: implement `lib/dragonias/session/runtime.ex`, `runtime/dm_runtime.ex`, `runtime/player_runtime.ex`, and `runtime_supervisor.ex`.

## Phase 4: Director flow and spectator projection

- [x] 4.1 RED: write failing integration tests in `test/dragonias/session/director_test.exs` for session start, initiative flow, dice-response loop, and blocked invalid requests.
- [x] 4.2 GREEN: implement `lib/dragonias/session/director.ex` to own phase machine, runtime routing, deterministic mechanics, and structured errors.
- [x] 4.3 RED: write failing projection tests in `test/dragonias/session/projection_test.exs` and LiveView tests in `test/dragonias_web/live/spectator_live_test.exs` for reveal-only updates.
- [x] 4.4 GREEN/REFACTOR: implement `lib/dragonias/session/projection.ex` and `lib/dragonias_web/live/spectator_live.ex` with PubSub-driven spectator state.

## Phase 5: End-to-end verification

- [x] 5.1 Add a supervised session integration test (`test/dragonias/session/session_flow_test.exs`) covering one MVP round with mocked DM/player outputs.
- [x] 5.2 Refactor prompt/contract fixtures and remove duplication across test support once all spec scenarios pass under `mix test`.
