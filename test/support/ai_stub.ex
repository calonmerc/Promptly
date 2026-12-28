defmodule Promptly.AIStub do
  @moduledoc """
  Fake AI endpoint for tests: answers the analysis request with a fixed reply and the voice
  description request with distinct voices for whoever is in the request.
  """

  @ages ["child", "young adult", "adult", "middle-aged", "older"]
  @pitches ["very low", "low", "medium", "high", "very high"]
  @tones ~w(warm dry bright smooth gravelly breathy)
  @paces ["very slow", "slow", "medium", "fast", "very fast"]

  @doc "A function for `Mox.stub(ClientMock, :chat, ...)`."
  def chat(analysis_reply) do
    fn _settings, messages, opts ->
      reply =
        if opts[:schema_name] == "voice_descriptions",
          do: voices_reply(messages),
          else: analysis_reply

      {:ok, %{content: reply, raw: reply, finish_reason: "stop"}}
    end
  end

  @doc "True when the chat request asks for voice descriptions."
  def voices_request?(opts), do: opts[:schema_name] == "voice_descriptions"

  @doc "Voices for every character named in the request, differing on all four traits."
  def voices_reply(messages) do
    [_, json] =
      messages |> Enum.at(1) |> Map.fetch!(:content) |> String.split("Characters:\n", parts: 2)

    voices =
      json
      |> Jason.decode!()
      |> Enum.with_index()
      |> Enum.map(fn {c, i} ->
        %{
          "character" => c["name"],
          "age" => Enum.at(@ages, i),
          "pitch" => Enum.at(@pitches, i),
          "tone" => Enum.at(@tones, i),
          "pace" => Enum.at(@paces, i),
          "description" => "Voice number #{i + 1}."
        }
      end)

    Jason.encode!(%{"voices" => voices})
  end
end
