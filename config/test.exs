import Config

# Configure your database
#
# The MIX_TEST_PARTITION environment variable can be used
# to provide built-in test partitioning in CI environment.
# Run `mix help test` for more information.
config :promptly, Promptly.Repo,
  database: Path.expand("../promptly_test.db", __DIR__),
  pool_size: 5,
  pool: Ecto.Adapters.SQL.Sandbox

# We don't run a server during test. If one is required,
# you can enable the server option below.
config :promptly, PromptlyWeb.Endpoint,
  http: [ip: {127, 0, 0, 1}, port: 4002],
  secret_key_base: "akgaAO/o+O0Om4Gc9g4ZR8zg/GUMGq/gNJ0yV2BlWDRLnLKdnaJTsO7X9NGFUAPs",
  server: false

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true

config :promptly, Oban, testing: :manual

config :promptly,
  data_dir: Path.expand("../tmp/test_data", __DIR__),
  ai_client: Promptly.AI.ClientMock,
  tts_client: Promptly.TTS.ClientMock,
  object_storage: Promptly.Storage.ObjectStorageMock,
  audio_source: Promptly.Audio.SourceMock

# Publishing tests count uploaded objects; one test turns this back on.
config :promptly, auto_channel_cover: false
