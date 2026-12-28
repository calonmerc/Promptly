defmodule PromptlyWeb.Api.RenderError do
  @moduledoc """
  `render_error` plug for `OpenApiSpex.Plug.CastAndValidate`: request validation problems become
  a 422 in the documented `Error` schema.
  """
  @behaviour Plug
  import Plug.Conn

  @impl Plug
  def init(errors), do: errors

  @impl Plug
  def call(conn, errors) do
    errors = List.wrap(errors)

    message =
      errors
      |> Enum.map_join("; ", &OpenApiSpex.Cast.Error.message/1)
      |> case do
        "" -> "The request is not valid."
        text -> text
      end

    body = Jason.encode!(%{error: %{code: "invalid_request", message: message}})

    conn
    |> put_resp_content_type("application/json")
    |> send_resp(422, body)
  end
end
