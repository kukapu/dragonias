# Runtime take_turn Specification

## Purpose

Defines how DM and Player runtimes produce autonomous turns by building prompts from their private context, calling the LLM, and validating the response.

## Requirements

### Requirement: take_turn callback

DmRuntime and PlayerRuntime MUST implement `take_turn/2` as a `GenServer.call`. The first argument is the PID; the second is a context map with `:shared_facts`, `:phase`, and `:initiative_order`. The Runtime behaviour MUST declare this callback.

#### Scenario: Successful turn

- GIVEN a runtime with stored `llm_client`, `private_facts`, and a `personality` field
- WHEN `take_turn/2` is called with a valid context map
- THEN the runtime MUST build a system prompt containing actor personality, private facts, and shared scene
- AND call `llm_client.complete/1` with the prompt
- AND pass the raw response through `Validator.validate_and_repair/3`
- AND return `{:ok, %ActionEnvelope{}}`

#### Scenario: LLM call failure

- GIVEN a runtime whose `llm_client.complete/1` returns `{:error, reason}`
- WHEN `take_turn/2` is invoked
- THEN the runtime MUST return `{:error, {:llm_failed, reason}}`

#### Scenario: Validation exhausted

- GIVEN the LLM returns content that fails validation and repair is exhausted
- WHEN `take_turn/2` is invoked
- THEN the runtime MUST return `{:error, {:validation_failed, details}}`

#### Scenario: Timeout on slow LLM

- GIVEN the LLM client does not respond within a configurable timeout (default 30s)
- WHEN `take_turn/2` is invoked
- THEN the runtime MUST return `{:error, :timeout}`
- AND the underlying `GenServer.call` MUST use the timeout option

### Requirement: Prompt isolation

The system MUST build prompts so that each runtime only sees its own private facts and shared facts. Player runtimes MUST NOT receive DM-private or other-player-private facts. DM runtimes MAY receive DM-private facts.

#### Scenario: Player prompt excludes hidden data

- GIVEN DM-private facts and Player-B private facts exist
- WHEN Player-A runtime builds its prompt
- THEN the prompt MUST contain only Player-A private facts and shared facts

#### Scenario: DM prompt includes all private data

- GIVEN DM-private facts exist
- WHEN DM runtime builds its prompt
- THEN the prompt MUST contain DM-private facts and shared facts

### Requirement: Backward compatibility

Adding `take_turn/2` to the Runtime behaviour MUST NOT break existing calls to `put_private_fact/2` and `packet/1`. Existing tests that use the manual `submit_action/2` Director API MUST continue to pass.

#### Scenario: Existing API still works

- GIVEN runtimes started with the existing `start_link/1` interface
- WHEN `put_private_fact/2` and `packet/1` are called
- THEN they MUST behave identically to before the change
