defmodule PromptlyWeb.Router do
  use PromptlyWeb, :router

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {PromptlyWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
  end

  pipeline :api do
    plug :accepts, ["json"]
    plug OpenApiSpex.Plug.PutApiSpec, module: PromptlyWeb.Api.Spec
  end

  scope "/", PromptlyWeb do
    get "/health", HealthController, :show
  end

  # REST API (no login, private networks only). The spec is generated from the controllers.
  scope "/api" do
    get "/docs", OpenApiSpex.Plug.SwaggerUI,
      path: "/api/openapi.json",
      # Bundled in priv/static/swagger-ui (no CDN: Promptly must work offline)
      swagger_ui_css_url: "/swagger-ui/swagger-ui.css",
      swagger_ui_js_bundle_url: "/swagger-ui/swagger-ui-bundle.js",
      swagger_ui_js_standalone_preset_url: "/swagger-ui/swagger-ui-standalone-preset.js"

    scope "/v1", PromptlyWeb.Api do
      pipe_through :api

      get "/shows", ShowController, :index
      get "/episodes", EpisodeController, :index
      post "/episodes", EpisodeController, :create
      get "/episodes/:id", EpisodeController, :show
      put "/episodes/:id/script", EpisodeController, :replace_script
      post "/episodes/:id/continue", EpisodeController, :continue
      post "/episodes/:id/publish", EpisodeController, :publish
      delete "/episodes/:id/publish", EpisodeController, :unpublish

      match :*, "/*path", NotFoundController, :show
    end

    scope "/" do
      pipe_through :api
      get "/openapi.json", OpenApiSpex.Plug.RenderSpec, []
    end
  end

  # Audio and images for the browser: /media/recordings/:id, /media/versions/:id,
  # /media/clips/:id, /media/covers/:id, /media/voices/:id (proxied Studio sample)
  scope "/media", PromptlyWeb do
    get "/:kind/:id", MediaController, :show
  end

  scope "/", PromptlyWeb do
    pipe_through :browser

    live "/", EpisodesLive
    live "/episodes/new", EpisodeLive.New
    live "/episodes/:id", EpisodeLive.Details
    live "/episodes/:id/script", EpisodeLive.Script
    live "/episodes/:id/cast", EpisodeLive.Cast
    live "/episodes/:id/review", EpisodeLive.Review
    live "/episodes/:id/render", EpisodeLive.Render
    live "/episodes/:id/publish", EpisodeLive.Publish
    live "/shows", ShowsLive.Index
    live "/shows/new", ShowsLive.Edit, :new
    live "/shows/:id", ShowsLive.Edit, :edit
    live "/library", LibraryLive
    live "/pronunciations", PronunciationsLive
    live "/settings", SettingsLive
  end
end
