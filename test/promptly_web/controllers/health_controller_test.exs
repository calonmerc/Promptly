defmodule PromptlyWeb.HealthControllerTest do
  use PromptlyWeb.ConnCase

  test "GET /health answers ok", %{conn: conn} do
    conn = get(conn, "/health")
    assert text_response(conn, 200) == "ok"
  end
end
