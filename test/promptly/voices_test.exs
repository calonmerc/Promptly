defmodule Promptly.VoicesTest do
  use Promptly.DataCase

  import Mox

  alias Promptly.{Episodes, Shows, Voices}

  setup :set_mox_from_context
  setup :verify_on_exit!

  setup do
    Voices.clear_cache()
    on_exit(&Voices.clear_cache/0)
    :ok
  end

  @voices [
    %{id: "v1", name: "Marlowe", description: "", language: "English", audio_url: nil},
    %{id: "v2", name: "Rue", description: "", language: "English", audio_url: nil}
  ]

  defp analyzed_episode(show_id \\ nil) do
    {:ok, ep} = Episodes.create_episode(%{script: "script", show_id: show_id})

    {:ok, ep} =
      Episodes.save_analysis(ep, %{
        title: "T",
        summary: "",
        show_notes: "",
        warnings: [],
        characters: [
          %{name: "Mara", description: "d", personality: "p", voice_hint: "h"},
          %{name: "Theo", description: "d", personality: "p", voice_hint: "h"}
        ],
        lines: [
          %{
            kind: "speech",
            character: "Mara",
            source_text: "Hi.",
            spoken_text: "Hi.",
            delivery: nil,
            gap_ms: 0
          },
          %{
            kind: "speech",
            character: "Theo",
            source_text: "Right.",
            spoken_text: "Right.",
            delivery: nil,
            gap_ms: 300
          },
          %{
            kind: "speech",
            character: "Mara",
            source_text: "It's been in the closet for 8 months.",
            spoken_text: "It's been in the closet for eight months.",
            delivery: nil,
            gap_ms: 300
          },
          %{
            kind: "speech",
            character: "Mara",
            source_text: "x",
            spoken_text:
              "A line that is clearly far too long to be a nice preview sample, so it should never be picked while shorter ones exist, going on and on and on and on and on and on and on and on and on and on.",
            delivery: nil,
            gap_ms: 300
          }
        ]
      })

    ep
  end

  describe "list_voices" do
    test "caches, and refresh bypasses the cache" do
      expect(Promptly.TTS.ClientMock, :voices, 2, fn _settings -> {:ok, @voices} end)
      assert {:ok, @voices} = Voices.list_voices()
      assert {:ok, @voices} = Voices.list_voices()
      assert {:ok, @voices} = Voices.refresh()
      assert {:ok, @voices} = Voices.list_voices()
    end

    test "expires after the TTL" do
      Application.put_env(:promptly, :voices_cache_ttl_ms, 0)
      on_exit(fn -> Application.delete_env(:promptly, :voices_cache_ttl_ms) end)
      expect(Promptly.TTS.ClientMock, :voices, 2, fn _ -> {:ok, @voices} end)
      assert {:ok, _} = Voices.list_voices()
      assert {:ok, _} = Voices.list_voices()
    end

    test "errors are not cached" do
      expect(Promptly.TTS.ClientMock, :voices, fn _ -> {:error, :down} end)
      expect(Promptly.TTS.ClientMock, :voices, fn _ -> {:ok, @voices} end)
      assert {:error, :down} = Voices.list_voices()
      assert {:ok, @voices} = Voices.list_voices()
    end
  end

  describe "cast memory" do
    test "show pick beats shared; show_id nil is shared only; case-insensitive" do
      {:ok, show} = Shows.create_show(%{name: "S"})
      {:ok, other} = Shows.create_show(%{name: "O"})

      assert Voices.remembered_voice("Mara", show.id) == nil
      assert {:ok, "v1"} = Voices.remember("Mara", show.id, "v1")

      assert Voices.remembered_voice("mara", show.id) == "v1"
      assert Voices.remembered_voice("MARA", nil) == "v1", "remember also saves a shared pick"

      assert Voices.remembered_voice("Mara", other.id) == "v1",
             "another show falls back to shared"

      assert {:ok, "v2"} = Voices.remember("Mara", other.id, "v2")
      assert Voices.remembered_voice("Mara", other.id) == "v2"
      assert Voices.remembered_voice("Mara", show.id) == "v1"
      assert Voices.remembered_voice("Mara", nil) == "v2", "latest pick becomes the shared one"

      assert {:ok, "v1"} = Voices.remember("Mara", nil, "v1")
      assert Voices.remembered_voice("Mara", other.id) == "v2"
      assert Repo.aggregate(Promptly.Voices.CastMemory, :count) == 3
    end

    test "preselect: current voice, then memory, dropping voices the Studio no longer has" do
      {:ok, show} = Shows.create_show(%{name: "S"})
      ep = analyzed_episode(show.id)
      [mara, theo] = ep.characters

      {:ok, _} = Voices.remember("Mara", show.id, "v1")
      {:ok, _} = Voices.remember("Theo", show.id, "gone")
      stub(Promptly.TTS.ClientMock, :voices, fn _ -> {:ok, @voices} end)
      assert Voices.preselect(ep) == %{mara.id => "v1", theo.id => nil}

      {:ok, _} = Episodes.set_character_voice(theo, "v2")
      assert Voices.preselect(ep) == %{mara.id => "v1", theo.id => "v2"}
    end

    test "preselect still works when the Studio cannot be reached" do
      ep = analyzed_episode()
      [mara, theo] = ep.characters
      {:ok, _} = Voices.remember("Mara", nil, "v1")
      stub(Promptly.TTS.ClientMock, :voices, fn _ -> {:error, :down} end)
      assert Voices.preselect(ep) == %{mara.id => "v1", theo.id => nil}
    end
  end

  describe "instructions setting" do
    test "defaults to true and can be switched" do
      assert Voices.instructions_enabled?("v1")
      assert {:ok, %{instructions_enabled: false}} = Voices.set_instructions_enabled("v1", false)
      refute Voices.instructions_enabled?("v1")
      assert Voices.instructions_enabled?("v2")
      assert {:ok, _} = Voices.set_instructions_enabled("v1", true)
      assert Voices.instructions_enabled?("v1")
      assert Repo.aggregate(Promptly.Voices.VoiceSetting, :count) == 1
    end
  end

  describe "sample_line_for" do
    test "picks a real spoken line of a good length" do
      ep = analyzed_episode()
      [mara, theo] = ep.characters
      assert Voices.sample_line_for(mara, ep) == "It's been in the closet for eight months."
      assert Voices.sample_line_for(theo, ep) == "Right."
    end

    test "nil when the character never speaks" do
      ep = analyzed_episode()
      {:ok, silent} = Repo.insert(%Promptly.Episodes.Character{name: "Quiet", episode_id: ep.id})
      assert Voices.sample_line_for(silent, ep) == nil
    end
  end

  describe "preview" do
    test "sends no instructions when disabled for the voice, and sends them when enabled" do
      expect(Promptly.TTS.ClientMock, :speak, fn _s, req ->
        assert req == %{voice: "v1", input: "Hello.", instructions: "warm", seed: nil}
        {:ok, "RIFF"}
      end)

      assert {:ok, "RIFF"} = Voices.preview("v1", "Hello.", instructions: "warm")

      {:ok, _} = Voices.set_instructions_enabled("v1", false)

      expect(Promptly.TTS.ClientMock, :speak, fn _s, req ->
        assert req.instructions == nil
        {:ok, "RIFF"}
      end)

      assert {:ok, "RIFF"} = Voices.preview("v1", "Hello.", instructions: "warm")
    end

    test "no instructions without a delivery note; long text is cut to the first chunk; errors pass through" do
      expect(Promptly.TTS.ClientMock, :speak, fn _s, req ->
        assert req.instructions == nil
        assert String.length(req.input) <= 4096
        {:error, {:rate_limited, 3}}
      end)

      assert {:error, {:rate_limited, 3}} = Voices.preview("v1", String.duplicate("Word. ", 2000))
      assert {:error, :empty_text} = Voices.preview("v1", "  ")
    end
  end
end
