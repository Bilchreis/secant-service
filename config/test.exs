import Config
config :secant_service, Oban, testing: :manual
config :secant_service, token_signing_secret: "aAAT96csYVHMuEPfYDoDI3pDRgj7THhG"

# The tests start what handles nodes themselves (test/support/node_case.ex), and must not
# discover real ones
config :secant_client, start_node_discover: false

config :secant_service,
  start_node_manager: false,
  node_state_timeout: 200,
  node_retry_interval: 100,
  recording_control_interval: 50

config :ash, policies: [show_policy_breakdowns?: true], disable_async?: true

# faster, and only acceptable in tests
config :bcrypt_elixir, :log_rounds, 1

config :secant_service, SecantService.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  # the TimescaleDB container from compose.dev.yml
  port: String.to_integer(System.get_env("PGPORT", "5435")),
  database: "secant_service_test#{System.get_env("MIX_TEST_PARTITION")}",
  pool: Ecto.Adapters.SQL.Sandbox,
  pool_size: System.schedulers_online() * 2,
  # processes of a test share its connection, and wait for each other
  queue_target: 5_000,
  queue_interval: 5_000

config :secant_service, SecantServiceWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "ifnc2osJzplwUj7akmZBq522GurBJer7DXPeyAVt2Ks8MD6dxsmP6vjcip0//TIa",
  server: false

config :secant_service, SecantService.Mailer, adapter: Swoosh.Adapters.Test

config :swoosh, :api_client, false

config :logger, level: :warning

config :phoenix, :plug_init_mode, :runtime

# a form without an id loses its input after a reconnect; LiveView only warns about it
config :phoenix_live_view,
  enable_expensive_runtime_checks: true,
  test_warnings: [missing_form_id: :raise]

config :secant_service, values_publish_interval: 10

# short waits, as tests stall nodes on purpose
config :secant_service,
  snapshot_timeout: 200,
  distributed_system_read_retry: 100,
  pulse_refresh_after: 30,
  xy_plot_settled: 250

# no scanning: tests call the loader of system definitions directly
config :secant_service, systems_poll_ms: false

# only node tests have a database connection for what outlives them (NodeCase)
config :secant_service, distributed_system_records: nil
config :secant_service, distributed_system_records_retry: 20

config :secant_service, schemata_req_options: [plug: {Req.Test, SecantService.Schemata}]
