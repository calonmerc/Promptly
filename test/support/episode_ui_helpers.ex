defmodule PromptlyWeb.EpisodeUIHelpers do
  @moduledoc false
  alias Promptly.{Episodes, Settings, Shows}

  def configure_ai do
    {:ok, _} = Settings.update(%{"ai_base_url" => "http://ai.test/v1", "ai_model" => "m"})
  end

  def voices do
    [
      %{id: "v1", name: "Warm", description: "", language: "en", audio_url: nil},
      %{id: "v2", name: "Dry", description: "", language: "en", audio_url: nil}
    ]
  end

  def show!(name \\ "Backyard") do
    {:ok, show} = Shows.create_show(%{name: name})
    show
  end

  @script "Mara: I bought it for $100.\nTheo: Of course you did, and that was very silly of you.\n[music]\nMara: Fair."

  def script, do: @script

  @doc "An analyzed episode: Mara and Theo, one changed line, one cue."
  def analyzed_episode(attrs \\ %{}) do
    {:ok, episode} = Episodes.create_episode(Map.merge(%{script: @script}, attrs))

    result = %{
      title: "Binoculars",
      summary: "A summary.",
      show_notes: "Notes.",
      warnings: ["Script text not covered: \"Extra\""],
      characters: [
        %{
          name: "Mara",
          description: "Co-host",
          personality: "Curious",
          voice_description: "A bright, quick voice with a youthful lilt.",
          voice_age: "young adult",
          voice_pitch: "high",
          voice_tone: "bright",
          voice_pace: "fast"
        },
        %{
          name: "Theo",
          description: "Expert",
          personality: "Dry",
          voice_description: "A slow, gravelly baritone.",
          voice_age: "older",
          voice_pitch: "low",
          voice_tone: "gravelly",
          voice_pace: "slow"
        }
      ],
      lines: [
        %{
          kind: "speech",
          character: "Mara",
          source_text: "I bought it for $100.",
          spoken_text: "I bought it for one hundred dollars.",
          delivery: nil,
          gap_ms: 0
        },
        %{
          kind: "speech",
          character: "Theo",
          source_text: "Of course you did, and that was very silly of you.",
          spoken_text: "Of course you did, and that was very silly of you.",
          delivery: "laughing",
          gap_ms: -200
        },
        %{kind: "cue", character: nil, source_text: "[music]", spoken_text: nil, gap_ms: 300},
        %{
          kind: "speech",
          character: "Mara",
          source_text: "Fair.",
          spoken_text: "Fair.",
          delivery: nil,
          gap_ms: 300
        }
      ]
    }

    {:ok, episode} = Episodes.save_analysis(episode, result, [])
    episode
  end
end
