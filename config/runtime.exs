import Config

# config/runtime.exs is executed for all environments, including
# during releases. It is executed after compilation and before the
# system starts, so it is typically used to load production configuration
# and secrets from environment variables or elsewhere. Do not define
# any compile-time configuration in here, as it won't be applied.
# The block below contains prod specific runtime configuration.

# ## Using releases
#
# If you use `mix release`, you need to explicitly enable the server
# by passing the PHX_SERVER=true when you start it:
#
#     PHX_SERVER=true bin/promptly start
#
# Alternatively, you can use `mix phx.gen.release` to generate a `bin/server`
# script that automatically sets the env var above.
if System.get_env("PHX_SERVER") do
  config :promptly, PromptlyWeb.Endpoint, server: true
end

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :promptly, PromptlyWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        # Static assets, except user uploads
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$"E,
        # Router, Controllers, LiveViews and LiveComponents
        ~r"lib/promptly_web/router\.ex$"E,
        ~r"lib/promptly_web/(controllers|live|components)/.*\.(ex|heex)$"E
      ]
    ]
end

if config_env() == :prod do
  data_dir = System.get_env("DATA_DIR", "/data")
  File.mkdir_p!(data_dir)

  config :promptly, data_dir: data_dir

  config :promptly,
         :studio_url,
         System.get_env("STUDIO_URL", "http://localhost:7860")

  config :promptly, Promptly.Repo,
    database: System.get_env("DATABASE_PATH", Path.join(data_dir, "promptly.db")),
    pool_size: String.to_integer(System.get_env("POOL_SIZE") || "5")

  # Generate the secret on first start and keep it in the data folder.
  secret_key_base =
    System.get_env("SECRET_KEY_BASE") ||
      (
        path = Path.join(data_dir, "secret_key_base")

        case File.read(path) do
          {:ok, key} when byte_size(key) >= 64 ->
            String.trim(key)

          _ ->
            key = Base.encode64(:crypto.strong_rand_bytes(64), padding: false)
            File.write!(path, key)
            File.chmod!(path, 0o600)
            key
        end
      )

  # Accept PHX_HOST written as "tower", "tower:4747" or "http://tower:4747"; only the host name
  # is used (the port comes from PORT).
  host =
    (System.get_env("PHX_HOST") || "localhost")
    |> String.trim()
    |> String.replace(~r{^https?://}i, "")
    |> String.split(["/", ":"], parts: 2)
    |> hd()
    |> case do
      "" -> "localhost"
      h -> h
    end

  port = String.to_integer(System.get_env("PORT", "4747"))

  origins =
    ["http://#{host}:#{port}", "http://#{host}"] ++
      String.split(System.get_env("CHECK_ORIGIN", ""), ",", trim: true)

  config :promptly, PromptlyWeb.Endpoint,
    url: [host: host, port: port, scheme: "http"],
    http: [ip: {0, 0, 0, 0}, port: port],
    check_origin: origins,
    secret_key_base: secret_key_base
end
