defmodule Promptly.Application do
  # See https://elixir.hexdocs.pm/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    children = [
      PromptlyWeb.Telemetry,
      Promptly.Repo,
      {Ecto.Migrator, repos: Application.fetch_env!(:promptly, :ecto_repos), skip: false},
      {Phoenix.PubSub, name: Promptly.PubSub},
      {Oban, Application.fetch_env!(:promptly, Oban)},
      # Start a worker by calling: Promptly.Worker.start_link(arg)
      # {Promptly.Worker, arg},
      # Start to serve requests, typically the last entry
      PromptlyWeb.Endpoint
    ]

    # See https://elixir.hexdocs.pm/Supervisor.html
    # for other strategies and supported options
    opts = [strategy: :one_for_one, name: Promptly.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  @impl true
  def config_change(changed, _new, removed) do
    PromptlyWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
