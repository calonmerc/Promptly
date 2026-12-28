defmodule PromptlyWeb.HealthController do
  use PromptlyWeb, :controller

  def show(conn, _params) do
    Ecto.Adapters.SQL.query!(Promptly.Repo, "SELECT 1")
    text(conn, "ok")
  end
end
