import Config

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :dragonias, DragoniasWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "z3QI4wKuAvzZvw6PUWflxwXnzaQcYdvuTfz+4q1fnzvnE/PP5h8Bwzo4XGtGK9xL",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

config :dragonias,
  llm_client: Dragonias.LLM.ClientMock,
  spectator_render_fallback_ms: 25,
  dice_modal_delay_ms: 0

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
