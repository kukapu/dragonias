# Session Spectator Projection Specification

## Requirements

### Requirement: Viewer projection is reveal-only and spectator-safe

The system MUST expose only shared or explicitly revealed information to the UI/viewer. The MVP projection SHOULD show current scene, active actor, public roll outcomes, revealed events, and generic retry/blocked status without leaking private prompts or raw invalid payloads.

#### Scenario: Public event is shown
- GIVEN a revealed narration or public roll is recorded
- WHEN projection updates
- THEN the viewer MUST see that event with current turn context

#### Scenario: Hidden or invalid data is filtered
- GIVEN DM-private, player-private, or invalid payload data exists
- WHEN projection is derived
- THEN hidden fields and invalid payload contents MUST NOT be exposed
