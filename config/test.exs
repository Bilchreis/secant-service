import Config
config :secant_service, Oban, testing: :manual
config :secant_service, token_signing_secret: "aAAT96csYVHMuEPfYDoDI3pDRgj7THhG"
# Node handling is driven by the tests: no UDP discovery of real SEC nodes and
# no NodeManager started with the application (see test/support/node_case.ex).
# The recording group (then only the NodeSupervisor) comes back quickly after a
# test has stopped it.
config :secant_client, start_node_discover: false

config :secant_service,
  start_node_manager: false,
  node_state_timeout: 200,
  node_retry_interval: 100,
  recording_control_interval: 50

config :ash, policies: [show_policy_breakdowns?: true], disable_async?: true

# Only in tests, remove the complexity from the password hashing algorithm
config :bcrypt_elixir, :log_rounds, 1

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :secant_service, SecantService.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  # The TimescaleDB container from compose.dev.yml; PGPORT overrides it
  port: String.to_integer(System.get_env("PGPORT", "5435")),
  database: "secant_service_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2,
  # processes of a test share its connection, and wait for each other
  queue_target: 5_000,
  queue_interval: 5_000

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :secant_service, SecantServiceWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "ifnc2osJzplwUj7akmZBq522GurBJer7DXPeyAVt2Ks8MD6dxsmP6vjcip0//TIa",
  server: false

# In test we don't send emails
config :secant_service, SecantService.Mailer, adapter: Swoosh.Adapters.Test

# Disable swoosh api client as it is only required for production adapters
config :swoosh, :api_client, false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks. A form without an
# id loses its input after a reconnect; LiveView only warns about it.
config :phoenix_live_view,
  enable_expensive_runtime_checks: true,
  test_warnings: [missing_form_id: :raise]

# NodeValues batches changed values; publish quickly so tests need not wait
config :secant_service, values_publish_interval: 10

# How long pages and services wait for nodes that do not answer, and how soon
# they ask again: tests stall nodes on purpose, and need not wait as long
config :secant_service,
  snapshot_timeout: 200,
  client_state_timeout: 250,
  distributed_system_read_retry: 100,
  pulse_refresh_after: 30,
  pulse_ask_again_after: 100,
  xy_plot_settled: 250

# Generating the ophyd class runs Python for every connected node; the test of
# the transformer turns it on
config :secant_service, generate_ophyd_class: false

# Tests drive the loader of runtime system definitions directly: no scanning
config :secant_service, systems_poll_ms: false

# Tests drive orphan finalisation sweeps directly: no background timer
config :secant_service, acquisition_finaliser_sweep_interval: false

# Only node tests have a database connection for what outlives them (NodeCase)
config :secant_service, distributed_system_records: nil
config :secant_service, distributed_system_records_retry: 20

# Schema repositories are served by Req.Test stubs, never fetched
config :secant_service, schemata_req_options: [plug: {Req.Test, SecantService.Schemata}]
