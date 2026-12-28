defmodule PromptlyWeb.Api.Schemas do
  @moduledoc "OpenAPI schemas for the Promptly REST API."

  require OpenApiSpex

  defmodule ErrorBody do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "ErrorBody",
        type: :object,
        description: "What went wrong.",
        properties: %{
          code: %OpenApiSpex.Schema{
            type: :string,
            description: "Stable machine-readable code.",
            enum:
              ~w(invalid_request invalid not_found version_not_found already_running not_published
               not_rendered version_file_unavailable private_show s3_not_configured storage_error),
            example: "not_found"
          },
          message: %OpenApiSpex.Schema{
            type: :string,
            description: "Readable explanation.",
            example: "Episode 42 was not found."
          }
        },
        required: [:code, :message],
        additionalProperties: false
      },
      struct?: false
    )
  end

  defmodule Error do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "Error",
        type: :object,
        description: "Every error response (4xx and 5xx) has this shape.",
        properties: %{error: PromptlyWeb.Api.Schemas.ErrorBody},
        required: [:error],
        additionalProperties: false,
        example: %{
          "error" => %{"code" => "not_found", "message" => "Episode 42 was not found."}
        }
      },
      struct?: false
    )
  end

  defmodule CastEntry do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "CastEntry",
        type: :object,
        description: "A remembered voice for a character name.",
        properties: %{
          character_name: %OpenApiSpex.Schema{type: :string, example: "Mara"},
          voice_id: %OpenApiSpex.Schema{type: :string, example: "v-mara"},
          voice_name: %OpenApiSpex.Schema{
            type: :string,
            description: "Name in the Studio. Left out when the Studio voice list is unavailable."
          },
          scope: %OpenApiSpex.Schema{
            type: :string,
            enum: ["show", "shared"],
            description:
              "`show`: remembered for this show. `shared`: remembered for any show; used when the show has no pick of its own."
          }
        },
        required: [:character_name, :voice_id, :scope]
      },
      struct?: false
    )
  end

  defmodule Show do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "Show",
        type: :object,
        properties: %{
          id: %OpenApiSpex.Schema{type: :integer, example: 1},
          name: %OpenApiSpex.Schema{type: :string, example: "Backyard Astronomy"},
          slug: %OpenApiSpex.Schema{type: :string, example: "backyard-astronomy"},
          publishable: %OpenApiSpex.Schema{
            type: :boolean,
            description: "Private shows (false) have no feed and cannot be published."
          },
          episode_count: %OpenApiSpex.Schema{type: :integer, minimum: 0},
          cast: %OpenApiSpex.Schema{
            type: :array,
            items: PromptlyWeb.Api.Schemas.CastEntry,
            description:
              "Remembered voices that new episodes of this show are cast with automatically."
          }
        },
        required: [:id, :name, :slug, :publishable, :episode_count, :cast]
      },
      struct?: false
    )
  end

  defmodule ShowList do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "ShowList",
        type: :object,
        properties: %{
          data: %OpenApiSpex.Schema{type: :array, items: PromptlyWeb.Api.Schemas.Show}
        },
        required: [:data]
      },
      struct?: false
    )
  end

  defmodule ShowRef do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "ShowRef",
        type: :object,
        nullable: true,
        description: "The show the episode belongs to, or null for a one-off.",
        properties: %{
          id: %OpenApiSpex.Schema{type: :integer},
          name: %OpenApiSpex.Schema{type: :string},
          slug: %OpenApiSpex.Schema{type: :string}
        },
        required: [:id, :name, :slug]
      },
      struct?: false
    )
  end

  defmodule Character do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "Character",
        type: :object,
        properties: %{
          name: %OpenApiSpex.Schema{type: :string, example: "Mara"},
          description: %OpenApiSpex.Schema{type: :string, nullable: true},
          voice_id: %OpenApiSpex.Schema{
            type: :string,
            nullable: true,
            description: "Studio voice id, null until a voice is assigned."
          },
          voice_description: %OpenApiSpex.Schema{
            type: :string,
            nullable: true,
            description: "How the character should sound (sound only). Null for non-speakers."
          },
          voice_age: %OpenApiSpex.Schema{
            type: :string,
            nullable: true,
            enum: Promptly.Analysis.VoiceDescriptions.traits()[:age] ++ [nil]
          },
          voice_pitch: %OpenApiSpex.Schema{
            type: :string,
            nullable: true,
            enum: Promptly.Analysis.VoiceDescriptions.traits()[:pitch] ++ [nil]
          },
          voice_tone: %OpenApiSpex.Schema{
            type: :string,
            nullable: true,
            enum: Promptly.Analysis.VoiceDescriptions.traits()[:tone] ++ [nil]
          },
          voice_pace: %OpenApiSpex.Schema{
            type: :string,
            nullable: true,
            enum: Promptly.Analysis.VoiceDescriptions.traits()[:pace] ++ [nil]
          }
        },
        required: [
          :name,
          :description,
          :voice_id,
          :voice_description,
          :voice_age,
          :voice_pitch,
          :voice_tone,
          :voice_pace
        ]
      },
      struct?: false
    )
  end

  defmodule Line do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "Line",
        type: :object,
        properties: %{
          position: %OpenApiSpex.Schema{type: :integer},
          kind: %OpenApiSpex.Schema{type: :string, enum: ["speech", "cue"]},
          character: %OpenApiSpex.Schema{type: :string, nullable: true},
          cue_name: %OpenApiSpex.Schema{type: :string, nullable: true},
          source_text: %OpenApiSpex.Schema{type: :string, nullable: true},
          spoken_text: %OpenApiSpex.Schema{type: :string, nullable: true},
          delivery: %OpenApiSpex.Schema{type: :string, nullable: true},
          gap_ms: %OpenApiSpex.Schema{type: :integer, nullable: true}
        },
        required: [:position, :kind, :character, :source_text, :spoken_text, :delivery, :gap_ms]
      },
      struct?: false
    )
  end

  defmodule Version do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "Version",
        type: :object,
        description: "One finished MP3 of an episode.",
        properties: %{
          id: %OpenApiSpex.Schema{type: :integer},
          number: %OpenApiSpex.Schema{type: :integer},
          duration_ms: %OpenApiSpex.Schema{type: :integer, nullable: true},
          size_bytes: %OpenApiSpex.Schema{type: :integer, nullable: true},
          audio_path: %OpenApiSpex.Schema{
            type: :string,
            example: "/media/versions/7",
            description: "Path on this server that serves the MP3."
          },
          cover_path: %OpenApiSpex.Schema{
            type: :string,
            nullable: true,
            example: "/media/covers/7",
            description: "Path on this server that serves the cover, or null."
          },
          created_at: %OpenApiSpex.Schema{type: :string, format: :"date-time"}
        },
        required: [:id, :number, :duration_ms, :size_bytes, :audio_path, :cover_path, :created_at]
      },
      struct?: false
    )
  end

  defmodule Publication do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "Publication",
        type: :object,
        properties: %{
          published: %OpenApiSpex.Schema{type: :boolean},
          version_id: %OpenApiSpex.Schema{type: :integer, nullable: true},
          feed_url: %OpenApiSpex.Schema{
            type: :string,
            nullable: true,
            description: "Public RSS feed URL. Null when not published."
          },
          audio_url: %OpenApiSpex.Schema{
            type: :string,
            nullable: true,
            description: "Public MP3 URL. Null when not published."
          },
          published_at: %OpenApiSpex.Schema{type: :string, format: :"date-time", nullable: true}
        },
        required: [:published, :version_id, :feed_url, :audio_url, :published_at]
      },
      struct?: false
    )
  end

  defmodule Status do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "EpisodeStatus",
        type: :string,
        enum: ~w(draft analyzed cast reviewed rendered),
        description:
          "Where the episode is in the flow: draft, analyzed (characters and lines extracted), cast (voices chosen), reviewed (ready to render), rendered (has at least one MP3)."
      },
      struct?: false
    )
  end

  defmodule PipelineState do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "PipelineState",
        type: :string,
        nullable: true,
        enum: ["running", "waiting", "failed", "done", nil],
        description:
          "State of the background pipeline. `running`: working. `waiting`: needs a human (see `pipeline_note`), then call continue. `failed`: see `pipeline_note`, then call continue to retry. `done`: finished. Null: the episode is driven by hand in the UI."
      },
      struct?: false
    )
  end

  defmodule EpisodeSummary do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "EpisodeSummary",
        type: :object,
        properties: %{
          id: %OpenApiSpex.Schema{type: :integer},
          number: %OpenApiSpex.Schema{type: :integer, nullable: true},
          title: %OpenApiSpex.Schema{type: :string, nullable: true},
          summary: %OpenApiSpex.Schema{type: :string, nullable: true},
          status: PromptlyWeb.Api.Schemas.Status,
          pipeline: PromptlyWeb.Api.Schemas.PipelineState,
          pipeline_note: %OpenApiSpex.Schema{type: :string, nullable: true},
          show: PromptlyWeb.Api.Schemas.ShowRef,
          one_off: %OpenApiSpex.Schema{type: :boolean},
          published: %OpenApiSpex.Schema{type: :boolean},
          inserted_at: %OpenApiSpex.Schema{type: :string, format: :"date-time"},
          updated_at: %OpenApiSpex.Schema{type: :string, format: :"date-time"}
        },
        required: [
          :id,
          :number,
          :title,
          :summary,
          :status,
          :pipeline,
          :pipeline_note,
          :show,
          :one_off,
          :published,
          :inserted_at,
          :updated_at
        ]
      },
      struct?: false
    )
  end

  defmodule Episode do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "Episode",
        type: :object,
        properties: %{
          id: %OpenApiSpex.Schema{type: :integer, example: 12},
          number: %OpenApiSpex.Schema{type: :integer, nullable: true},
          title: %OpenApiSpex.Schema{type: :string, nullable: true},
          summary: %OpenApiSpex.Schema{type: :string, nullable: true},
          show_notes: %OpenApiSpex.Schema{type: :string, nullable: true},
          status: PromptlyWeb.Api.Schemas.Status,
          pipeline: PromptlyWeb.Api.Schemas.PipelineState,
          pipeline_note: %OpenApiSpex.Schema{type: :string, nullable: true},
          auto_render: %OpenApiSpex.Schema{type: :boolean},
          auto_publish: %OpenApiSpex.Schema{type: :boolean},
          show: PromptlyWeb.Api.Schemas.ShowRef,
          one_off: %OpenApiSpex.Schema{type: :boolean},
          warnings: %OpenApiSpex.Schema{
            type: :array,
            items: %OpenApiSpex.Schema{type: :string},
            description: "Notes from the script analysis."
          },
          characters: %OpenApiSpex.Schema{
            type: :array,
            items: PromptlyWeb.Api.Schemas.Character
          },
          lines_count: %OpenApiSpex.Schema{type: :integer, minimum: 0},
          lines: %OpenApiSpex.Schema{
            type: :array,
            items: PromptlyWeb.Api.Schemas.Line,
            description: "Only present with `?include=lines`."
          },
          versions: %OpenApiSpex.Schema{
            type: :array,
            items: PromptlyWeb.Api.Schemas.Version,
            description: "Newest first."
          },
          publication: PromptlyWeb.Api.Schemas.Publication,
          inserted_at: %OpenApiSpex.Schema{type: :string, format: :"date-time"},
          updated_at: %OpenApiSpex.Schema{type: :string, format: :"date-time"}
        },
        required: [
          :id,
          :number,
          :title,
          :summary,
          :show_notes,
          :status,
          :pipeline,
          :pipeline_note,
          :auto_render,
          :auto_publish,
          :show,
          :one_off,
          :warnings,
          :characters,
          :lines_count,
          :versions,
          :publication,
          :inserted_at,
          :updated_at
        ]
      },
      struct?: false
    )
  end

  defmodule EpisodeResponse do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "EpisodeResponse",
        type: :object,
        properties: %{data: PromptlyWeb.Api.Schemas.Episode},
        required: [:data]
      },
      struct?: false
    )
  end

  defmodule ListMeta do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "ListMeta",
        type: :object,
        properties: %{
          total: %OpenApiSpex.Schema{
            type: :integer,
            description: "Episodes matching the filters."
          },
          limit: %OpenApiSpex.Schema{type: :integer},
          offset: %OpenApiSpex.Schema{type: :integer}
        },
        required: [:total, :limit, :offset]
      },
      struct?: false
    )
  end

  defmodule EpisodeList do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "EpisodeList",
        type: :object,
        properties: %{
          data: %OpenApiSpex.Schema{type: :array, items: PromptlyWeb.Api.Schemas.EpisodeSummary},
          meta: PromptlyWeb.Api.Schemas.ListMeta
        },
        required: [:data, :meta]
      },
      struct?: false
    )
  end

  defmodule CreateEpisodeRequest do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "CreateEpisodeRequest",
        type: :object,
        properties: %{
          script: %OpenApiSpex.Schema{
            type: :string,
            minLength: 1,
            description: "The script, in nearly any format."
          },
          show: %OpenApiSpex.Schema{
            type: :string,
            nullable: true,
            description:
              "Show slug or numeric id (as a string). Omitted or null: a one-off episode."
          },
          auto_render: %OpenApiSpex.Schema{
            type: :boolean,
            default: true,
            description: "Render as soon as the episode is reviewed."
          },
          auto_publish: %OpenApiSpex.Schema{
            type: :boolean,
            default: false,
            description:
              "Publish the new version to the feed after rendering. Implies `auto_render`."
          },
          drop_unmatched_cues: %OpenApiSpex.Schema{
            type: :boolean,
            default: false,
            description:
              "Drop cues (music, sound effects) that have no clip instead of waiting for you."
          }
        },
        required: [:script],
        additionalProperties: false,
        example: %{
          "script" => "MARA: Welcome back!\nTHEO: Today: binoculars.",
          "show" => "backyard-astronomy",
          "auto_render" => true,
          "auto_publish" => true,
          "drop_unmatched_cues" => true
        }
      },
      struct?: false
    )
  end

  defmodule ReplaceScriptRequest do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "ReplaceScriptRequest",
        type: :object,
        properties: %{
          script: %OpenApiSpex.Schema{
            type: :string,
            minLength: 1,
            description: "The new script, in nearly any format."
          },
          auto_render: %OpenApiSpex.Schema{
            type: :boolean,
            description:
              "Render as soon as the episode is reviewed. Default: the episode's setting."
          },
          auto_publish: %OpenApiSpex.Schema{
            type: :boolean,
            description: "Publish after rendering. Default: the episode's setting."
          },
          drop_unmatched_cues: %OpenApiSpex.Schema{
            type: :boolean,
            description: "Drop cues without a clip. Default: the episode's setting."
          }
        },
        required: [:script],
        additionalProperties: false,
        example: %{"script" => "MARA: Welcome back!\nTHEO: Today: telescopes."}
      },
      struct?: false
    )
  end

  defmodule ContinueRequest do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "ContinueRequest",
        type: :object,
        description: "Any field left out keeps its current value on the episode.",
        properties: %{
          auto_render: %OpenApiSpex.Schema{type: :boolean},
          auto_publish: %OpenApiSpex.Schema{type: :boolean},
          drop_unmatched_cues: %OpenApiSpex.Schema{type: :boolean}
        },
        additionalProperties: false,
        example: %{"auto_publish" => true, "drop_unmatched_cues" => true}
      },
      struct?: false
    )
  end

  defmodule PublishRequest do
    require OpenApiSpex

    OpenApiSpex.schema(
      %{
        title: "PublishRequest",
        type: :object,
        properties: %{
          version_id: %OpenApiSpex.Schema{
            type: :integer,
            description: "Version to publish. Default: the latest version."
          }
        },
        additionalProperties: false,
        example: %{"version_id" => 7}
      },
      struct?: false
    )
  end
end
