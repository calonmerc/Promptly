# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :promptly,
  data_dir: "priv/data",
  ecto_repos: [Promptly.Repo],
  generators: [timestamp_type: :utc_datetime]

# Configure the endpoint
config :promptly, PromptlyWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  render_errors: [
    formats: [html: PromptlyWeb.ErrorHTML, json: PromptlyWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: Promptly.PubSub,
  live_view: [signing_salt: "x38wEbHy"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  promptly: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  promptly: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

config :promptly, Oban,
  engine: Oban.Engines.Lite,
  notifier: Oban.Notifiers.Isolated,
  repo: Promptly.Repo,
  # Studio takes one request at a time, so rendering is serial.
  plugins: [{Oban.Lifeline, rescue_after: :timer.minutes(30)}],
  queues: [render: 1, publish: 2, pipeline: 2]

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
