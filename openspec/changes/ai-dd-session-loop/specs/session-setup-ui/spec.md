# Session Setup UI Specification

## Purpose

Defines the Setup LiveView where users configure a D&D session (scenario, DM style, player characters) and launch it.

## Requirements

### Requirement: Character configuration

The Setup LiveView MUST allow configuring 2–4 player characters. Each character MUST have a `name` (non-empty string) and a `role` (non-empty string, e.g., "Fighter", "Wizard").

#### Scenario: Add player characters

- GIVEN the Setup form is rendered
- WHEN the user adds 2 characters with names and roles
- THEN the form MUST display both characters and remain valid

#### Scenario: Minimum character count

- GIVEN the user has configured only 1 character
- WHEN the form is submitted
- THEN validation MUST reject the submission with an error

#### Scenario: Maximum character count

- GIVEN the user has configured 4 characters
- WHEN the user attempts to add a 5th
- THEN the form MUST prevent adding more than 4

### Requirement: DM personality configuration

The Setup LiveView MUST allow configuring a DM personality/style as a non-empty text field (e.g., "Grimdark", "Whimsical").

#### Scenario: DM personality field

- GIVEN the Setup form is rendered
- WHEN the user fills in the DM personality field
- THEN the value MUST be included in the session configuration

#### Scenario: Empty DM personality rejected

- GIVEN the DM personality field is blank
- WHEN the form is submitted
- THEN validation MUST reject the submission

### Requirement: Scenario setting selection

The Setup LiveView MUST allow choosing a scenario setting from a predefined list. The list MUST include at least 3 options.

#### Scenario: Scenario selection

- GIVEN the Setup form is rendered
- WHEN the user selects a scenario
- THEN the selection MUST be included in the session configuration

#### Scenario: No scenario selected

- GIVEN no scenario is selected
- WHEN the form is submitted
- THEN validation MUST reject the submission

### Requirement: Session start and Director creation

On valid form submission, the Setup LiveView MUST generate a unique `session_id`, start a Director GenServer under a DynamicSupervisor with all configuration (scenario, DM personality, character list, LLM client), register it in a Registry, and redirect to the SpectatorLive for that session.

#### Scenario: Successful session creation

- GIVEN a valid configuration with 3 characters, a DM personality, and a scenario
- WHEN the form is submitted
- THEN a Director MUST be started under the DynamicSupervisor
- AND registered in the Registry under the generated `session_id`
- AND the LiveView MUST redirect to `/sessions/{session_id}`

#### Scenario: Director receives full config

- GIVEN the form is submitted with scenario "Underdark", personality "Grimdark", and characters [{name: "Aria", role: "Fighter"}]
- WHEN the Director is started
- THEN it MUST receive `scenario`, `dm_personality`, `player_ids`, and `actor_configs` as keyword opts

### Requirement: Registry lookup

The Director MUST be registered in a Registry at start time using `{:via, Registry, {Dragonias.Session.Registry, session_id}}`. Any process that knows the `session_id` MUST be able to look up the Director PID.

#### Scenario: Lookup by session_id

- GIVEN a Director was started with `session_id: "abc-123"`
- WHEN `Registry.lookup(Dragonias.Session.Registry, "abc-123")` is called
- THEN it MUST return `[{pid, _}]`

### Requirement: Application supervision

The application supervision tree MUST include a `DynamicSupervisor` (for Directors) and a `Registry` (for session lookup) as children.

#### Scenario: Supervision tree includes required processes

- GIVEN the application is started
- WHEN checking `Supervisor.which_children/1`
- THEN both `Dragonias.Session.DynamicSupervisor` and `Dragonias.Session.Registry` MUST be present
