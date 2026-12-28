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
  end

  scope "/", PromptlyWeb do
    get "/health", HealthController, :show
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
