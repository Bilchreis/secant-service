import Config

# `mix assets.deploy` generates the manifest
config :secant_service, SecantServiceWeb.Endpoint,
  cache_static_manifest: "priv/static/cache_manifest.json",
  check_origin: :conn

config :swoosh, api_client: Swoosh.ApiClient.Finch, finch_name: SecantService.Finch

config :swoosh, local: false

config :logger, level: :info
