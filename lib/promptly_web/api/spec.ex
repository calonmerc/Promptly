defmodule PromptlyWeb.Api.Spec do
  @moduledoc "The OpenAPI document for the Promptly REST API, generated from the controllers."
  @behaviour OpenApiSpex.OpenApi

  alias OpenApiSpex.{Info, OpenApi, Paths, Server, Tag}

  @description """
  Send a script, get a podcast episode. Promptly analyzes the script, casts the characters with
  the voices it remembers for the show, renders the audio and can publish it to the show's feed.

  **No authentication.** This API has the same trust model as the web UI: it must only be
  reachable from a private network (for example Tailscale) or behind your own authentication.
  Never expose it to the internet.

  Every error response has the shape `{"error": {"code": "...", "message": "..."}}`.

  ## Pipeline

  `POST /episodes` returns `202` right away. The episode then moves through the background
  pipeline; poll `GET /episodes/{id}` and watch `pipeline` and `status`.

  | `pipeline` | Meaning |
  |---|---|
  | `running` | Working: analyzing, casting, rendering or publishing. |
  | `waiting` | A human is needed (a character has no remembered voice, or a cue has no clip). `pipeline_note` says what. Fix it in the UI, then `POST /episodes/{id}/continue`. |
  | `failed` | Something broke; `pipeline_note` says what. `POST /episodes/{id}/continue` retries. |
  | `done` | Finished (rendered, and published when asked). |
  | `null` | The episode is driven by hand in the UI. |

  `status` is the episode's stage: `draft` -> `analyzed` -> `cast` -> `reviewed` -> `rendered`.
  """

  @impl OpenApiSpex.OpenApi
  def spec do
    %OpenApi{
      openapi: "3.0.3",
      info: %Info{title: "Promptly API", version: "1.0.0", description: @description},
      servers: [%Server{url: "/", description: "This Promptly server"}],
      tags: [
        %Tag{name: "Shows", description: "Shows and their remembered voices."},
        %Tag{name: "Episodes", description: "Create, inspect and drive episodes."},
        %Tag{name: "Publishing", description: "Publish episodes to the RSS feed."}
      ],
      paths: Paths.from_router(PromptlyWeb.Router)
    }
    |> OpenApiSpex.resolve_schema_modules()
  end
end
