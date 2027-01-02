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
    # How long (ms) a query may wait for a connection before queries are refused.
    # With the default of 50, slow plot queries make writes of readings fail. Much
    # longer, and pages hang when the database is down.
    queue_target: 1_000,
    socket_options: maybe_ipv6

  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      raise """
      environment variable SECRET_KEY_BASE is missing.
      You can generate one by calling: mix phx.gen.secret
      """

  host = System.get_env("PHX_HOST") || "example.com"

  port =
    case Integer.parse(System.get_env("PORT") || "4000") do
      {port, ""} when port in 1..65_535 -> port
      _ -> raise "PORT must be a number from 1 to 65535, got: #{inspect(System.get_env("PORT"))}"
    end

  config :secant_service, :dns_cluster_query, System.get_env("DNS_CLUSTER_QUERY")

  setting = fn name -> if (value = System.get_env(name)) not in [nil, ""], do: value end

  listener = [
    ip: {0, 0, 0, 0, 0, 0, 0, 0},
    port: port,
    # A stop waits 15 s for the connections that have sent nothing, which browsers
    # open in advance: for all together with one acceptor, for one after the
    # other with several. It has to leave time to store the readings.
    thousand_island_options: [num_acceptors: 1]
  ]

  case setting.("HTTPS") || "on" do
    "on" ->
      # Neither is needed here: bin/migrate and bin/check_systems work without a
      # certificate, and the web server does not start with files it can't use.
      certificate =
        for {option, name} <- [certfile: "SSL_CERT_PATH", keyfile: "SSL_KEY_PATH"],
            path = setting.(name) do
          if Path.type(path) != :absolute do
            raise "#{name} must be an absolute path, got: #{inspect(path)}"
          end

          {option, path}
        end

      if length(certificate) == 1 do
        raise "SSL_CERT_PATH and SSL_KEY_PATH must be set both, or neither. " <>
                "With neither, bin/server makes a self-signed certificate."
      end

      # Browsers break off the handshake to show their warning, and plain HTTP
      # fails in it. Erlang would log each as a notice.
      quiet = [transport_options: [log_level: :warning]]

      https =
        Keyword.update!(listener ++ certificate, :thousand_island_options, &(&1 ++ quiet))

      config :secant_service, SecantServiceWeb.Endpoint,
        url: [host: host, port: port, scheme: "https"],
        http: false,
        https: https

    "off" ->
      config :secant_service, :https, :off

      config :secant_service, SecantServiceWeb.Endpoint,
        url: [host: host, port: port, scheme: "http"],
        http: listener

    other ->
      raise "HTTPS must be on or off, got: #{inspect(other)}"
  end

  config :secant_service, SecantServiceWeb.Endpoint, secret_key_base: secret_key_base

  config :secant_service,
    token_signing_secret:
      System.get_env("TOKEN_SIGNING_SECRET") ||
        raise("Missing environment variable `TOKEN_SIGNING_SECRET`!")

  config :secant_service,
    data_retention_days: String.to_integer(System.get_env("DATA_RETENTION_DAYS") || "30"),
    trash_retention_days: String.to_integer(System.get_env("TRASH_RETENTION_DAYS") || "7")
end
