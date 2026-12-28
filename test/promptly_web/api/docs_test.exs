defmodule PromptlyWeb.Api.DocsTest do
  use PromptlyWeb.ConnCase, async: true

  test "the docs page uses only bundled assets", %{conn: conn} do
    body = conn |> get("/api/docs") |> html_response(200)

    assert body =~ "/swagger-ui/swagger-ui.css"
    assert body =~ "/swagger-ui/swagger-ui-bundle.js"
    assert body =~ "/swagger-ui/swagger-ui-standalone-preset.js"
    assert body =~ "/api/openapi.json"

    # nothing may be loaded from another host
    refute body =~ ~r{(src|href)=["']https?://}i
  end

  test "the bundled Swagger UI files are served", %{conn: conn} do
    for {file, type} <- [
          {"swagger-ui.css", "text/css"},
          {"swagger-ui-bundle.js", "javascript"},
          {"swagger-ui-standalone-preset.js", "javascript"}
        ] do
      resp = get(conn, "/swagger-ui/#{file}")
      assert resp.status == 200
      assert [ct | _] = get_resp_header(resp, "content-type")
      assert ct =~ type
    end
  end
end
