defmodule PromptlyWeb.Api.Presenter do
  @moduledoc "Turns shows and episodes into the JSON maps described in `PromptlyWeb.Api.Schemas`."

  alias Promptly.{Publishing, Rendering, Settings}
  alias Promptly.Episodes.Episode
  alias Promptly.Publishing.Publication

  @doc "The full episode. Options: `:lines` (include the lines)."
  def episode(%Episode{} = ep, opts \\ []) do
    base = %{
      id: ep.id,
      number: ep.number,
      title: ep.title,
      summary: ep.summary,
      show_notes: ep.show_notes,
      status: ep.status,
      pipeline: ep.pipeline,
      pipeline_note: ep.pipeline_note,
      auto_render: ep.auto_render,
      auto_publish: ep.auto_publish,
      show: show_ref(ep.show),
      one_off: ep.one_off,
      warnings: ep.warnings || [],
      characters: Enum.map(ep.characters, &character/1),
      lines_count: length(ep.lines),
      versions: Enum.map(Rendering.list_versions(ep.id), &version/1),
      publication: publication(ep),
      inserted_at: ep.inserted_at,
      updated_at: ep.updated_at
    }

    if opts[:lines], do: Map.put(base, :lines, Enum.map(ep.lines, &line/1)), else: base
  end

  def summary(%Episode{} = ep, published?) do
    %{
      id: ep.id,
      number: ep.number,
      title: ep.title,
      summary: ep.summary,
      status: ep.status,
      pipeline: ep.pipeline,
      pipeline_note: ep.pipeline_note,
      show: show_ref(ep.show),
      one_off: ep.one_off,
      published: published?,
      inserted_at: ep.inserted_at,
      updated_at: ep.updated_at
    }
  end

  defp character(c) do
    %{
      name: c.name,
      description: c.description,
      voice_id: c.voice_id,
      voice_description: c.voice_description,
      voice_age: c.voice_age,
      voice_pitch: c.voice_pitch,
      voice_tone: c.voice_tone,
      voice_pace: c.voice_pace
    }
  end

  defp show_ref(nil), do: nil
  defp show_ref(show), do: %{id: show.id, name: show.name, slug: show.slug}

  defp line(l) do
    %{
      position: l.position,
      kind: l.kind,
      character: l.character && l.character.name,
      cue_name: l.cue_name,
      source_text: l.source_text,
      spoken_text: l.spoken_text,
      delivery: l.delivery,
      gap_ms: l.gap_ms
    }
  end

  defp version(v) do
    %{
      id: v.id,
      number: v.number,
      duration_ms: v.duration_ms,
      size_bytes: v.size_bytes,
      audio_path: "/media/versions/#{v.id}",
      cover_path: if(v.cover_file in [nil, ""], do: nil, else: "/media/covers/#{v.id}"),
      created_at: v.inserted_at
    }
  end

  defp publication(%Episode{} = ep) do
    case Publishing.status(ep) do
      {:published, %Publication{} = pub} ->
        urls? = Settings.s3_configured?(Settings.get())
        scope = if ep.one_off or is_nil(ep.show), do: :one_offs, else: ep.show

        %{
          published: true,
          version_id: pub.version_id,
          feed_url: if(urls?, do: Publishing.feed_url(scope)),
          audio_url: if(urls? and pub.audio_key, do: Publishing.object_url(pub.audio_key)),
          published_at: pub.published_at
        }

      :unpublished ->
        %{published: false, version_id: nil, feed_url: nil, audio_url: nil, published_at: nil}
    end
  end
end
