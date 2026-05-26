# Session Orchestration Specification

## Requirements

### Requirement: Director is workflow-only

The system MUST run one Director-owned session loop. The Director MUST route turns and MUST NOT decide fiction, outcomes, or player choices.

#### Scenario: Session start
- GIVEN a new session
- WHEN startup completes
- THEN the Director MUST create state stores and issue the first structured DM turn

#### Scenario: Narrative boundary
- GIVEN fiction is unresolved
- WHEN the workflow advances
- THEN the Director MUST request DM/player JSON instead of resolving the fiction itself

### Requirement: Turn order and dice are deterministic

The system MUST establish initiative from Director-mediated d20 rolls, persist one roster, advance one actor at a time, and fulfill allowed dice requests before the turn continues.

#### Scenario: Initiative setup
- GIVEN combat starts without an order
- WHEN initiative is requested
- THEN the Director MUST collect roll results and publish one turn list

#### Scenario: Action and roll flow
- GIVEN an active actor submits an action with a dice request
- WHEN the request is valid for the current phase
- THEN the Director MUST return the roll result and await the next response

#### Scenario: Invalid phase request
- GIVEN an agent requests a deterministic action not allowed now
- WHEN the Director evaluates it
- THEN it MUST return a structured error and preserve turn state
