defmodule Promptly.Rendering.Recorder do
  @moduledoc """
  Records one speech line through the TTS client and keeps only that line's current
  recording (the old file and row are replaced).
  """
  import Ecto.Query

  alias Promptly.{Paths, Repo}
  alias Promptly.Rendering.{Chunking, FFmpeg, Pronunciation, Recording}
  alias Promptly.TTS.Client
  alias Promptly.Voices.VoiceSetting

  @max_rate_limit_retries 10

  @type error :: {:out_of_memory, String.t()} | {:failed, String.t()}

  @doc """
  What would be recorded for the line: `%{voice_id:, text:, instructions:}`.
  `text` is the stored spoken text (no pronunciation applied).
  """
  def params(line, character) do
    voice_id = character && character.voice_id

    %{
      voice_id: voice_id,
      text: line.spoken_text || "",
      instructions: instructions(line.delivery, voice_id)
    }
  end

  @doc "Is the existing recording still valid for the line as it is now?"
  def current?(_line, _character, nil), do: false

  def current?(line, character, %Recording{} = rec) do
    p = params(line, character)

    rec.text == p.text and rec.voice_id == p.voice_id and rec.delivery == p.instructions and
      is_binary(rec.file) and File.exists?(Paths.join("recordings", rec.file))
  end

  @doc """
  Record the line. Options: `:settings` (required), `:entries` (pronunciation list),
  `:seed` (integer, defaults to a deterministic one), `:existing` (current recording row or nil).
  """
  @spec record(map(), map() | nil, keyword()) :: {:ok, Recording.t()} | {:error, error}
  def record(line, character, opts) do
    p = params(line, character)
    settings = Keyword.fetch!(opts, :settings)
    entries = Keyword.get(opts, :entries, [])
    seed = Keyword.get_lazy(opts, :seed, fn -> default_seed(line, p) end)
    existing = Keyword.get(opts, :existing)

    with :ok <- check_voice(line, character, p),
         :ok <- check_text(line, p),
         spoken = Pronunciation.apply(p.text, entries),
         {:ok, tmp_wav} <- synthesize(settings, p, spoken, seed),
         {:ok, duration} <- FFmpeg.duration_ms(tmp_wav) |> wrap_failed() do
      store(line, p, seed, duration, tmp_wav, existing)
    end
  end

  @doc "A random seed for redo."
  def fresh_seed(previous \\ nil) do
    seed = :rand.uniform(4_294_967_295)
    if seed == previous, do: fresh_seed(previous), else: seed
  end

  defp default_seed(line, p), do: :erlang.phash2({line.id, p.text, p.voice_id}, 4_294_967_296)

  defp instructions(delivery, voice_id) do
    delivery = delivery && String.trim(delivery)

    if delivery in [nil, ""] or not instructions_enabled?(voice_id), do: nil, else: delivery
  end

  defp instructions_enabled?(nil), do: true

  defp instructions_enabled?(voice_id) do
    case Repo.one(from v in VoiceSetting, where: v.voice_id == ^voice_id, limit: 1) do
      nil -> true
      %{instructions_enabled: enabled} -> enabled
    end
  end

  defp check_voice(line, character, p) do
    cond do
      is_nil(character) ->
        {:error,
         {:failed, "Line #{line.position} has no speaker. Pick a character for it in Review."}}

      p.voice_id in [nil, ""] ->
        {:error, {:failed, "#{character.name} has no voice yet. Pick one in Cast."}}

      true ->
        :ok
    end
  end

  defp check_text(line, p) do
    if String.trim(p.text) == "",
      do: {:error, {:failed, "Line #{line.position} has no text to speak."}},
      else: :ok
  end

  defp wrap_failed({:ok, _} = ok), do: ok
  defp wrap_failed({:error, msg}), do: {:error, {:failed, msg}}

  # Returns {:ok, path_to_wav_in_tmp}
  defp synthesize(settings, p, spoken, seed) do
    chunks = Chunking.split(spoken)
    work = Path.join(Paths.dir("tmp"), "rec-#{unique()}")
    File.mkdir_p!(work)

    result =
      chunks
      |> Enum.with_index()
      |> Enum.reduce_while({:ok, []}, fn {chunk, i}, {:ok, acc} ->
        req = %{voice: p.voice_id, input: chunk, instructions: p.instructions, seed: seed}

        case speak(settings, req, @max_rate_limit_retries) do
          {:ok, bytes} ->
            path = Path.join(work, "chunk-#{i}.wav")
            File.write!(path, bytes)
            {:cont, {:ok, [path | acc]}}

          {:error, _} = error ->
            {:halt, error}
        end
      end)

    case result do
      {:ok, [single]} ->
        {:ok, single}

      {:ok, paths} ->
        out = Path.join(work, "joined.wav")
        concat_wavs(Enum.reverse(paths), out, work)

      {:error, reason} ->
        File.rm_rf(work)
        {:error, translate(reason)}
    end
  end

  defp concat_wavs(paths, out, work) do
    list = Path.join(work, "list.txt")
    File.write!(list, Enum.map_join(paths, "\n", &"file '#{&1}'") <> "\n")

    case FFmpeg.run(["-f", "concat", "-safe", "0", "-i", list, "-c", "copy", out]) do
      {:ok, _} -> {:ok, out}
      {:error, msg} -> {:error, {:failed, msg}}
    end
  end

  defp speak(settings, req, retries_left) do
    case Client.impl().speak(settings, req) do
      {:ok, bytes} when is_binary(bytes) ->
        {:ok, bytes}

      {:error, {:rate_limited, secs}} when retries_left > 0 ->
        sleep().(max(secs, 1) * 1000)
        speak(settings, req, retries_left - 1)

      {:error, other} ->
        {:error, other}
    end
  end

  defp sleep, do: Application.get_env(:promptly, :render_sleep, &Process.sleep/1)

  defp translate({:out_of_memory, msg}), do: {:out_of_memory, msg}

  defp translate({:rate_limited, _}),
    do: {:failed, "The voice server kept asking us to wait. Try again in a few minutes."}

  defp translate({:http, status, body}),
    do: {:failed, "The voice server answered #{status}: #{String.slice(to_string(body), 0, 300)}"}

  defp translate({:transport, reason}),
    do: {:failed, "Could not reach the voice server: #{inspect(reason)}"}

  defp translate(other), do: {:failed, "Voice server error: #{inspect(other)}"}

  defp store(line, p, seed, duration, tmp_wav, existing) do
    file = "line#{line.id}-#{unique()}.wav"
    dest = Paths.join("recordings", file)
    File.mkdir_p!(Path.dirname(dest))

    case File.rename(tmp_wav, dest) do
      :ok -> :ok
      {:error, _} -> File.cp!(tmp_wav, dest)
    end

    File.rm_rf(Path.dirname(tmp_wav))

    attrs = %{
      file: file,
      voice_id: p.voice_id,
      text: p.text,
      delivery: p.instructions,
      seed: seed,
      duration_ms: duration,
      line_id: line.id
    }

    existing = existing || Repo.get_by(Recording, line_id: line.id)

    result =
      case existing do
        nil -> %Recording{} |> Recording.changeset(attrs) |> Repo.insert()
        rec -> rec |> Recording.changeset(attrs) |> Repo.update()
      end

    case result do
      {:ok, rec} ->
        if existing && existing.file && existing.file != file,
          do: File.rm(Paths.join("recordings", existing.file))

        {:ok, rec}

      {:error, cs} ->
        File.rm(dest)
        {:error, {:failed, "Could not save the recording: #{inspect(cs.errors)}"}}
    end
  end

  defp unique, do: :crypto.strong_rand_bytes(5) |> Base.url_encode64(padding: false)
end
