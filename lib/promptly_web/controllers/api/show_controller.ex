defmodule PromptlyWeb.Api.ShowController do
  use PromptlyWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias PromptlyWeb.Api.{Queries, Schemas}
  alias Promptly.Voices

  plug OpenApiSpex.Plug.CastAndValidate, render_error: PromptlyWeb.Api.RenderError

  tags(["Shows"])

  operation(:index,
    operation_id: "listShows",
    summary: "List shows",
    description:
      "Every show with its episode count and the voices remembered for its characters. `voice_name` is looked up in the Studio and left out when the Studio is not reachable.",
    responses: %{
      200 => {"Shows", "application/json", Schemas.ShowList},
      422 => {"Invalid request", "application/json", Schemas.Error}
    }
  )

  def index(conn, _params) do
    voices = voice_names()

    data =
      for %{show: show, episode_count: count, cast: cast} <- Queries.list_shows() do
        %{
          id: show.id,
          name: show.name,
          slug: show.slug,
          publishable: show.publishable,
          episode_count: count,
          cast: Enum.map(cast, &put_voice_name(&1, voices))
        }
      end

    json(conn, %{data: data})
  end

  defp voice_names do
    case Voices.list_voices() do
      {:ok, voices} -> Map.new(voices, &{&1.id, &1.name})
      _ -> %{}
    end
  rescue
    _ -> %{}
  end

  defp put_voice_name(entry, voices) do
    case Map.get(voices, entry.voice_id) do
      nil -> entry
      name -> Map.put(entry, :voice_name, name)
    end
  end
end
