import Config

if System.get_env("PHX_SERVER") do
  config :secant_service, SecantServiceWeb.Endpoint, server: true
end

# Directory of SECoP system definitions compiled and reloaded at runtime.
# In dev, an empty value turns off the default from config/dev.exs.
if config_env() != :test do
  case System.get_env("SECANT_SYSTEMS_DIR") do
    nil -> nil
    "" -> config :secant_service, :systems_dir, nil
    dir -> config :secant_service, :systems_dir, dir
  end
end

# LOG_LEVEL=debug shows per-request and per-component detail when
# troubleshooting; the default is :info (config/dev.exs, config/prod.exs).
if config_env() != :test do
  case System.get_env("LOG_LEVEL") do
    level when level in ~w(debug info notice warning error) ->
      config :logger, level: String.to_existing_atom(level)

    nil ->
      nil

    "" ->
      nil

    other ->
      raise "LOG_LEVEL must be one of debug, info, notice, warning or error, got: #{inspect(other)}"
  end
end

if config_env() == :prod do
  database_url =
    System.get_env("DATABASE_URL") ||
      raise """
      environment variable DATABASE_URL is missing.
      For example: ecto://USER:PASS@HOST/DATABASE
      """

  maybe_ipv6 = if System.get_env("ECTO_IPV6") in ~w(true 1), do: [:inet6], else: []

  config :secant_service, SecantService.Repo,
    url: database_url,
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "10"),
    socket_options: maybe_ipv6

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"
  port = String.to_integer(System.get_env("PORT") || "4000")

  config :secant_service, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  config :secant_service, SecantServiceWeb.Endpoint,
    url: [host: host, port: 443, scheme: "https"],
    http: [
      ip: {0, 0, 0, 0, 0, 0, 0, 0},
      port: port
    ],
    secret_key_base: secret_key_base

  config :secant_service,
    token_signing_secret:
      System.get_env("TOKEN_SIGNING_SECRET") ||
        raise("Missing environment variable `TOKEN_SIGNING_SECRET`!")

  config :secant_service,
    data_retention_days: String.to_integer(System.get_env("DATA_RETENTION_DAYS") || "30"),
    trash_retention_days: String.to_integer(System.get_env("TRASH_RETENTION_DAYS") || "7")
end
