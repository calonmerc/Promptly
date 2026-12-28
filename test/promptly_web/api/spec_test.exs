defmodule PromptlyWeb.Api.SpecTest do
  use PromptlyWeb.ConnCase

  import PromptlyWeb.ApiHelpers

  @operations %{
    {"get", "/api/v1/shows"} => "listShows",
    {"post", "/api/v1/episodes"} => "createEpisode",
    {"get", "/api/v1/episodes"} => "listEpisodes",
    {"get", "/api/v1/episodes/{id}"} => "getEpisode",
    {"put", "/api/v1/episodes/{id}/script"} => "replaceScript",
    {"post", "/api/v1/episodes/{id}/continue"} => "continueEpisode",
    {"post", "/api/v1/episodes/{id}/publish"} => "publishEpisode",
    {"delete", "/api/v1/episodes/{id}/publish"} => "unpublishEpisode"
  }

  setup %{conn: conn} do
    %{doc: conn |> api_get("/api/openapi.json") |> json_response(200)}
  end

  test "is a well-formed OpenAPI 3 document", %{doc: doc} do
    assert doc["openapi"] =~ ~r/^3\.\d+\.\d+$/
    assert doc["info"]["title"] == "Promptly API"
    assert doc["info"]["version"] == "1.0.0"
    assert doc["info"]["description"] =~ "No authentication"
    assert [%{"url" => "/"}] = doc["servers"]
    assert Enum.sort(Enum.map(doc["tags"], & &1["name"])) == ["Episodes", "Publishing", "Shows"]

    # round trip through the library's own structs: the document decodes into a valid OpenApi
    assert %OpenApiSpex.OpenApi{} = OpenApiSpex.OpenApi.Decode.decode(doc)
    assert doc == doc |> Jason.encode!() |> Jason.decode!()
  end

  test "every route exists with its operationId, tag, summary and 2xx and 4xx responses", %{
    doc: doc
  } do
    for {{method, path}, operation_id} <- @operations do
      op = get_in(doc, ["paths", path, method])
      assert op, "missing #{method} #{path}"
      assert op["operationId"] == operation_id
      assert op["summary"] not in [nil, ""]
      assert [_ | _] = op["tags"]
      codes = Map.keys(op["responses"])
      assert Enum.any?(codes, &String.starts_with?(&1, "2")), "#{operation_id}: no 2xx"
      assert Enum.any?(codes, &String.starts_with?(&1, "4")), "#{operation_id}: no 4xx"

      for {code, resp} <- op["responses"], String.starts_with?(code, "4") or code == "502" do
        assert resp["content"]["application/json"]["schema"]["$ref"] ==
                 "#/components/schemas/Error",
               "#{operation_id} #{code} must use the Error schema"
      end
    end

    paths = for {path, ops} <- doc["paths"], method <- Map.keys(ops), do: {method, path}
    assert Enum.sort(paths) == Enum.sort(Map.keys(@operations))
  end

  test "operation ids are unique and all $refs resolve", %{doc: doc} do
    ids = for {_, ops} <- doc["paths"], {_, op} <- ops, do: op["operationId"]
    assert ids == Enum.uniq(ids)

    schemas = doc["components"]["schemas"]
    refs = collect_refs(doc)
    assert refs != []

    for "#/components/schemas/" <> name <- refs do
      assert Map.has_key?(schemas, name), "dangling $ref to #{name}"
    end
  end

  test "request bodies carry examples and the Error schema is documented", %{doc: doc} do
    create = doc["paths"]["/api/v1/episodes"]["post"]
    assert create["requestBody"]["required"] == true
    assert %{"script" => _} = doc["components"]["schemas"]["CreateEpisodeRequest"]["example"]

    err = doc["components"]["schemas"]["Error"]
    assert err["required"] == ["error"]
    body = doc["components"]["schemas"]["ErrorBody"]
    assert Enum.sort(body["required"]) == ["code", "message"]
  end

  test "parameters are typed", %{doc: doc} do
    params = doc["paths"]["/api/v1/episodes"]["get"]["parameters"]
    by_name = Map.new(params, &{&1["name"], &1["schema"]})
    assert by_name["limit"]["type"] == "integer"
    assert by_name["limit"]["maximum"] == 200
    assert by_name["one_off"]["type"] == "boolean"
    assert by_name["pipeline"]["enum"] == ~w(running waiting failed done)

    [id] =
      doc["paths"]["/api/v1/episodes/{id}"]["get"]["parameters"]
      |> Enum.filter(&(&1["in"] == "path"))

    assert id["schema"]["type"] == "integer"
    assert id["required"] == true
  end

  test "Swagger UI is served and points at the spec", %{conn: conn} do
    conn = get(conn, "/api/docs")
    html = html_response(conn, 200)
    assert html =~ "swagger-ui"
    assert html =~ "/api/openapi.json"
  end

  test "unknown API paths answer with the Error schema", %{conn: conn} do
    conn |> api_get("/api/v1/nope") |> assert_error(404, "not_found")
  end

  defp collect_refs(%{"$ref" => ref}), do: [ref]

  defp collect_refs(map) when is_map(map),
    do: map |> Map.values() |> Enum.flat_map(&collect_refs/1)

  defp collect_refs(list) when is_list(list), do: Enum.flat_map(list, &collect_refs/1)
  defp collect_refs(_), do: []
end
