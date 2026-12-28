defmodule PromptlyWeb.Api.EpisodeController do
  use PromptlyWeb, :controller
  use OpenApiSpex.ControllerSpecs

  alias OpenApiSpex.Schema
  alias Promptly.{Episodes, Pipeline, Publishing, Rendering}
  alias PromptlyWeb.Api.{Presenter, Queries, Schemas}

  plug OpenApiSpex.Plug.CastAndValidate, render_error: PromptlyWeb.Api.RenderError

  action_fallback PromptlyWeb.Api.FallbackController

  @id_param [
    id: [in: :path, description: "Episode id.", schema: %Schema{type: :integer}, required: true]
  ]

  @error_422 {"Invalid request", "application/json", Schemas.Error}
  @error_404 {"Not found", "application/json", Schemas.Error}

  ## List

  operation(:index,
    operation_id: "listEpisodes",
    summary: "List episodes",
    description: "Newest first. Filter by show, one-off, status or pipeline state.",
    tags: ["Episodes"],
    parameters: [
      show: [
        in: :query,
        description: "Only this show: slug or numeric id.",
        schema: %Schema{type: :string},
        example: "backyard-astronomy"
      ],
      one_off: [
        in: :query,
        description: "`true`: only one-offs. `false`: only episodes of a show.",
        schema: %Schema{type: :boolean}
      ],
      status: [in: :query, description: "Episode status.", schema: Schemas.Status],
      pipeline: [
        in: :query,
        description: "Pipeline state.",
        schema: %Schema{type: :string, enum: ~w(running waiting failed done)}
      ],
      limit: [
        in: :query,
        description: "Page size (default 50, max 200).",
        schema: %Schema{type: :integer, minimum: 1, maximum: 200, default: 50}
      ],
      offset: [
        in: :query,
        description: "Episodes to skip (default 0).",
        schema: %Schema{type: :integer, minimum: 0, default: 0}
      ]
    ],
    responses: %{
      200 => {"Episodes", "application/json", Schemas.EpisodeList},
      404 => {"Unknown show", "application/json", Schemas.Error},
      422 => @error_422
    }
  )

  def index(conn, _params) do
    show_ref = conn.params[:show]

    with {:ok, show_id} <- resolve_show(show_ref) do
      filters =
        %{
          show_id: show_id,
          one_off: conn.params[:one_off],
          status: conn.params[:status],
          pipeline: conn.params[:pipeline],
          limit: conn.params[:limit],
          offset: conn.params[:offset]
        }

      {episodes, published, meta} = Queries.list_episodes(filters)

      json(conn, %{
        data: Enum.map(episodes, &Presenter.summary(&1, MapSet.member?(published, &1.id))),
        meta: meta
      })
    end
  end

  ## Show

  operation(:show,
    operation_id: "getEpisode",
    summary: "Get an episode",
    tags: ["Episodes"],
    parameters:
      @id_param ++
        [
          include: [
            in: :query,
            description: "`lines` adds the episode's lines.",
            schema: %Schema{type: :string, enum: ["lines"]}
          ]
        ],
    responses: %{
      200 => {"The episode", "application/json", Schemas.EpisodeResponse},
      404 => @error_404,
      422 => @error_422
    }
  )

  def show(conn, %{id: id} = params) do
    with {:ok, ep} <- fetch(id), do: render_episode(conn, 200, ep, params[:include] == "lines")
  end

  ## Create

  operation(:create,
    operation_id: "createEpisode",
    summary: "Send a script",
    description: """
    Creates an episode and starts the pipeline in the background. Returns `202` at once with the
    episode (`status: "draft"`, `pipeline: "running"`); poll `GET /episodes/{id}`.

    When the show remembers a voice for every character the episode goes all the way through
    without help. Otherwise it stops with `pipeline: "waiting"` and a note; assign voices in the
    UI and call `POST /episodes/{id}/continue`.

    `auto_publish: true` publishes the rendered episode to the show's feed (or the shared
    one-offs feed) and implies rendering. It is rejected up front (422) for private shows and
    when S3 is not configured.
    """,
    tags: ["Episodes"],
    request_body:
      {"The script and options", "application/json", Schemas.CreateEpisodeRequest, required: true},
    responses: %{
      202 => {"Accepted; the pipeline is running", "application/json", Schemas.EpisodeResponse},
      404 => {"Unknown show", "application/json", Schemas.Error},
      422 => @error_422
    }
  )

  def create(conn, _params) do
    body = conn.body_params

    with {:ok, show_id} <- resolve_show(body[:show]),
         {:ok, ep} <-
           Pipeline.submit(%{
             script: body[:script],
             show_id: show_id,
             auto_render: body[:auto_render],
             auto_publish: body[:auto_publish],
             drop_unmatched_cues: body[:drop_unmatched_cues]
           }),
         {:ok, ep} <- fetch(ep.id) do
      render_episode(conn, 202, ep)
    end
  end

  ## Replace the script

  operation(:replace_script,
    operation_id: "replaceScript",
    summary: "Replace the script",
    description: """
    Replaces the episode's script and analyzes the new one from scratch in the background.
    Returns `202` at once; poll `GET /episodes/{id}`. The pipeline then carries on as for a new
    episode (cast from remembered voices, review, render when `auto_render` is on).

    If the analysis fails, nothing changes and the episode shows `pipeline: "failed"` with a note.
    When it works, the lines and their recordings, title, summary and show notes are replaced.
    Finished versions and publications are kept. Characters with the same name keep their voice,
    and characters edited in the UI keep their edits.

    Rejected with `409` while the episode's pipeline or a render is running.
    """,
    tags: ["Episodes"],
    parameters: @id_param,
    request_body:
      {"The new script and options", "application/json", Schemas.ReplaceScriptRequest,
       required: true},
    responses: %{
      202 => {"Accepted; the pipeline is running", "application/json", Schemas.EpisodeResponse},
      404 => @error_404,
      409 => {"The pipeline or a render is already running", "application/json", Schemas.Error},
      422 => @error_422
    }
  )

  def replace_script(conn, %{id: id}) do
    body = conn.body_params

    opts =
      for key <- [:auto_render, :auto_publish, :drop_unmatched_cues],
          not is_nil(body[key]),
          do: {key, body[key]}

    with {:ok, _} <- Pipeline.replace_script(id, body[:script], opts), {:ok, ep} <- fetch(id) do
      render_episode(conn, 202, ep)
    end
  end

  ## Continue

  operation(:continue,
    operation_id: "continueEpisode",
    summary: "Resume the pipeline",
    description:
      "Resumes a `waiting` or `failed` pipeline (for example after assigning voices in the UI). Finished steps are skipped. Fields left out keep the episode's current setting.",
    tags: ["Episodes"],
    parameters: @id_param,
    request_body: {"Options", "application/json", Schemas.ContinueRequest, required: false},
    responses: %{
      202 => {"Accepted; the pipeline is running", "application/json", Schemas.EpisodeResponse},
      404 => @error_404,
      409 => {"The pipeline is already running", "application/json", Schemas.Error},
      422 => @error_422
    }
  )

  def continue(conn, %{id: id}) do
    body = conn.body_params

    opts =
      for key <- [:auto_render, :auto_publish, :drop_unmatched_cues],
          not is_nil(body[key]),
          do: {key, body[key]}

    with {:ok, _} <- Pipeline.continue(id, opts), {:ok, ep} <- fetch(id) do
      render_episode(conn, 202, ep)
    end
  end

  ## Publish

  operation(:publish,
    operation_id: "publishEpisode",
    summary: "Publish an episode",
    description:
      "Uploads a version and updates the feed, then returns. This is synchronous and can take a while. Publishing again replaces the published version.",
    tags: ["Publishing"],
    parameters: @id_param,
    request_body: {"Options", "application/json", Schemas.PublishRequest, required: false},
    responses: %{
      200 => {"The episode, now published", "application/json", Schemas.EpisodeResponse},
      404 => {"Unknown episode or version", "application/json", Schemas.Error},
      409 =>
        {"No rendered version, or the version's files are unavailable", "application/json",
         Schemas.Error},
      422 =>
        {"Invalid request, private show or S3 not configured", "application/json", Schemas.Error},
      502 => {"The storage server failed", "application/json", Schemas.Error}
    }
  )

  def publish(conn, %{id: id}) do
    with {:ok, ep} <- fetch(id),
         {:ok, version_id} <- version_to_publish(id, conn.body_params[:version_id]),
         {:ok, _pub} <- Publishing.publish(id, version_id),
         {:ok, ep} <- fetch(ep.id) do
      render_episode(conn, 200, ep)
    end
  end

  defp version_to_publish(_id, version_id) when is_integer(version_id), do: {:ok, version_id}

  defp version_to_publish(id, nil) do
    case Rendering.list_versions(id) do
      [latest | _] -> {:ok, latest.id}
      [] -> {:error, :no_versions}
    end
  end

  operation(:unpublish,
    operation_id: "unpublishEpisode",
    summary: "Unpublish an episode",
    description: "Removes the episode from the feed and deletes its uploaded files.",
    tags: ["Publishing"],
    parameters: @id_param,
    responses: %{
      200 => {"The episode, no longer published", "application/json", Schemas.EpisodeResponse},
      404 => @error_404,
      409 => {"The episode is not published", "application/json", Schemas.Error},
      422 => {"Invalid request, or S3 not configured", "application/json", Schemas.Error},
      502 => {"The storage server failed", "application/json", Schemas.Error}
    }
  )

  def unpublish(conn, %{id: id}) do
    with {:ok, _} <- fetch(id),
         {:ok, _} <- Publishing.unpublish(id),
         {:ok, ep} <- fetch(id) do
      render_episode(conn, 200, ep)
    end
  end

  ## Helpers

  defp fetch(id) do
    case Episodes.get_episode(id) do
      nil -> {:error, {:not_found, "Episode #{id}"}}
      ep -> {:ok, ep}
    end
  end

  defp resolve_show(nil), do: {:ok, nil}

  defp resolve_show(ref) do
    case Queries.find_show(ref) do
      nil -> {:error, {:not_found, "Show #{inspect(ref)}"}}
      show -> {:ok, show.id}
    end
  end

  defp render_episode(conn, status, ep, lines? \\ false) do
    conn
    |> put_status(status)
    |> json(%{data: Presenter.episode(ep, lines: lines?)})
  end
end
