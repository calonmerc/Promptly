defmodule PromptlyWeb.Api.NotFoundController do
  @moduledoc "Catch-all for unknown paths under /api/v1, answered with the `Error` schema."
  use Phoenix.Controller, formats: [:json]

  def show(conn, _params) do
    PromptlyWeb.Api.FallbackController.respond(
      conn,
      404,
      "not_found",
      "No such endpoint: #{conn.method} #{conn.request_path}"
    )
  end
end
