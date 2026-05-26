# Private Knowledge Boundaries Specification

## Requirements

### Requirement: Shared and private knowledge are isolated

The system MUST keep separate shared, DM-private, and per-player state. Player knowledge MUST remain isolated until a valid update marks it revealed.

#### Scenario: Private fact stays hidden
- GIVEN Player A receives a private fact
- WHEN Player B receives context
- THEN Player B MUST NOT receive that fact

#### Scenario: Explicit reveal
- GIVEN a private fact is marked revealed
- WHEN state is applied
- THEN the fact MUST move into shared state

### Requirement: Turn packets respect visibility

The system MUST build each DM/player packet from only that actor's allowed scopes; DM packets MAY include DM-private context, and player packets MUST exclude hidden notes and other players' private state.

#### Scenario: Packet filtering
- GIVEN hidden DM notes or another player's private state exists
- WHEN a player packet is built
- THEN that hidden information MUST be excluded
