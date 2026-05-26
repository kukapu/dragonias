# Agent JSON Contracts Specification

## Requirements

### Requirement: Agent turns are schema-valid JSON only

The system MUST exchange DM/player turns as schema-valid JSON only. OpenRouter via Req MUST be the LLM transport boundary, and the Director MUST use validated JSON as control-flow input.

#### Scenario: Valid turn envelope
- GIVEN the Director requests a turn
- WHEN the runtime returns schema-valid JSON
- THEN the Director MUST process that envelope

#### Scenario: Invalid envelope
- GIVEN an agent returns freeform text, malformed JSON, or a schema mismatch
- WHEN validation runs
- THEN the runtime SHOULD perform bounded repair and MUST reject unrepaired output

#### Scenario: Call or repair failure
- GIVEN repair fails or the OpenRouter call fails
- WHEN the retry budget is exhausted
- THEN the session MUST emit a structured error and MUST NOT silently advance
