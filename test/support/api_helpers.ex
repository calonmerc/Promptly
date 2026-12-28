defmodule PromptlyWeb.ApiHelpers do
  @moduledoc false
  import Phoenix.ConnTest
  import Plug.Conn
  import ExUnit.Assertions

  @endpoint PromptlyWeb.Endpoint

  def api_get(conn, path), do: conn |> put_req_header("accept", "application/json") |> get(path)

  def api_delete(conn, path),
    do: conn |> put_req_header("accept", "application/json") |> delete(path)

  def api_post(conn, path, body \\ nil) do
    conn = put_req_header(conn, "accept", "application/json")

    case body do
      nil ->
        post(conn, path)

      raw when is_binary(raw) ->
        conn |> put_req_header("content-type", "application/json") |> post(path, raw)

      map ->
        conn
        |> put_req_header("content-type", "application/json")
        |> post(path, Jason.encode!(map))
    end
  end

  def api_put(conn, path, body) do
    conn
    |> put_req_header("accept", "application/json")
    |> put_req_header("content-type", "application/json")
    |> put(path, Jason.encode!(body))
  end

  @doc "Assert the body is the documented Error schema and return {code, message}."
  def assert_error(conn, status, code) do
    assert %{"error" => %{"code" => ^code, "message" => message}} =
             body = json_response(conn, status)

    assert map_size(body) == 1
    assert is_binary(message) and message != ""
    message
  end
end
