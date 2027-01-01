import Config
config :ash, policies: [show_policy_breakdowns?: true]

# Configure your database
config :secant_service, SecantService.Repo,
  username: "postgres",
  password: "postgres",
  hostname: "localhost",
  # The TimescaleDB container from compose.dev.yml; PGPORT overrides it
  port: String.to_integer(System.get_env("PGPORT", "5435")),
  database: "secant_service_dev",
  stacktrace: true,
  show_sensitive_data_on_connection_error: true,
  pool_size: 20,
  timeout: 80_000,
  queue_target: 5000,
  queue_interval: 5000

# Only reachable from this machine. `DEV_LAN=1 mix phx.server` opens it to the
# local network, for example for a phone: unencrypted and without a login.
dev_ip = if System.get_env("DEV_LAN") == "1", do: {0, 0, 0, 0}, else: {127, 0, 0, 1}

config :secant_service, SecantServiceWeb.Endpoint,
  http: [ip: dev_ip, port: 4000],
  check_origin: :conn,
  code_reloader: true,
  debug_errors: true,
  secret_key_base: "7UOA/+8zNANcQZisNos432hRFTnldwEKAjIjwCI/e1ZdmW4xYecfjSZ3CSuvF7xU",
  watchers: [
    esbuild: {Esbuild, :install_and_run, [:secant_service, ~w(--sourcemap=inline --watch)]},
    tailwind: {Tailwind, :install_and_run, [:secant_service, ~w(--watch)]}
  ]

config :secant_service, SecantServiceWeb.Endpoint,
  live_reload: [
    patterns: [
      ~r"priv/static/(?!uploads/).*(js|css|png|jpeg|jpg|gif|svg)$",
      ~r"priv/gettext/.*(po)$",
      ~r"lib/secant_service_web/(controllers|live|components|system_view|session_interval)/.*(ex|heex)$"
    ]
  ]

config :secant_service, dev_routes: true, token_signing_secret: "FRcr0lkCVZSbVYKzKjl2MtPHp7KAbdx0"

config :logger, :console, format: "[$level] $message\n"

config :logger,
  level: :info,
  truncate: :infinity

config :phoenix, :stacktrace_depth, 20
config :phoenix, :plug_init_mode, :runtime

config :phoenix_live_view,
  debug_heex_annotations: true,
  debug_attributes: true,
  enable_expensive_runtime_checks: true

config :swoosh, :api_client, false

# Load the SECoP system definitions of a secant-systems checkout next to this
# one (https://github.com/Bilchreis/secant-systems), reloaded within seconds of
# a change there. SECANT_SYSTEMS_DIR points elsewhere, or turns it off when
# set empty (config/runtime.exs).
secant_systems_lib = Path.expand("../../secant-systems/lib", __DIR__)

if File.dir?(secant_systems_lib) do
  config :secant_service, :systems_dir, secant_systems_lib
end
