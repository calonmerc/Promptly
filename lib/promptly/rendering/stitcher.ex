defmodule Promptly.Rendering.Stitcher do
  @moduledoc """
  Places recordings, cues, intro and outro on a timeline and mixes them with ONE ffmpeg
  run per pass. The filter graph is read from a script file (`-filter_complex_script`),
  so 300+ lines never hit command-line length limits.

  Loudness is normalised in two passes (measure, then apply the measured values) to
  -16 LUFS. The true-peak target is -1.5 dBTP, which leaves room for MP3 encoding to stay
  at or below -1 dBTP.
  """
  alias Promptly.{Paths, Repo}
  alias Promptly.Audio.Source
  alias Promptly.Library.Clip
  alias Promptly.Rendering.FFmpeg

  @default_gap_ms 300
  @same_speaker_gap_ms 150
  @max_overlap_ms 600
  @outro_gap_ms 500
  @target_lufs -16
  @target_tp -1.5

  @type item :: %{
          kind: :intro | :outro | :speech | :cue,
          path: Path.t(),
          duration_ms: non_neg_integer(),
          gap_ms: integer() | nil,
          speaker: term()
        }

  # --- items --------------------------------------------------------------

  @doc """
  Build the ordered items for an episode. `lines` are ordered, with `:character` loaded;
  `recordings` maps line_id => recording. Cue lines with no clip are skipped.
  """
  @spec build_items(map(), [map()], map()) :: {:ok, [item]} | {:error, String.t()}
  def build_items(episode, lines, recordings) do
    show = episode.show

    with {:ok, intro} <- clip_item(show && show.intro_clip_id, :intro, nil),
         {:ok, body} <- body_items(lines, recordings),
         {:ok, outro} <- clip_item(show && show.outro_clip_id, :outro, @outro_gap_ms) do
      {:ok, Enum.reject([intro], &is_nil/1) ++ body ++ Enum.reject([outro], &is_nil/1)}
    end
  end

  defp body_items(lines, recordings) do
    Enum.reduce_while(lines, {:ok, []}, fn line, {:ok, acc} ->
      case line_item(line, recordings) do
        {:ok, nil} -> {:cont, {:ok, acc}}
        {:ok, item} -> {:cont, {:ok, [item | acc]}}
        {:error, _} = error -> {:halt, error}
      end
    end)
    |> case do
      {:ok, items} -> {:ok, Enum.reverse(items)}
      error -> error
    end
  end

  defp line_item(%{kind: "speech"} = line, recordings) do
    if String.trim(line.spoken_text || "") == "" do
      {:ok, nil}
    else
      case Map.get(recordings, line.id) do
        nil ->
          {:error, "Line #{line.position} has not been recorded yet."}

        rec ->
          {:ok,
           %{
             kind: :speech,
             path: Paths.join("recordings", rec.file),
             duration_ms: rec.duration_ms,
             gap_ms: line.gap_ms,
             speaker: line.character_id,
             line_id: line.id
           }}
      end
    end
  end

  defp line_item(%{kind: "cue"} = line, _recordings) do
    case clip_item(line.clip_id, :cue, line.gap_ms) do
      {:ok, nil} -> {:ok, nil}
      {:ok, item} -> {:ok, Map.put(item, :line_id, line.id)}
      error -> error
    end
  end

  defp line_item(_other, _), do: {:ok, nil}

  defp clip_item(nil, _kind, _gap), do: {:ok, nil}

  defp clip_item(clip_id, kind, gap) do
    case Repo.get(Clip, clip_id) do
      nil ->
        {:ok, nil}

      clip ->
        with {:ok, path} <- Source.impl().path(clip) |> wrap(clip),
             {:ok, ms} <- FFmpeg.duration_ms(path) do
          {:ok,
           %{kind: kind, path: path, duration_ms: ms, gap_ms: gap, speaker: nil, clip_id: clip.id}}
        end
    end
  end

  defp wrap({:ok, path}, _clip), do: {:ok, path}

  defp wrap({:error, reason}, clip),
    do: {:error, "Could not get the audio for clip \"#{clip.name}\": #{inspect(reason)}"}

  # --- timeline -----------------------------------------------------------

  @doc """
  Add `:start_ms` to every item. A line starts at the previous end plus its gap. A negative
  gap overlaps the previous item (at most #{@max_overlap_ms} ms) only if both have a speaker and
  the speakers differ; otherwise a #{@same_speaker_gap_ms} ms gap is used. A missing gap is
  #{@default_gap_ms} ms. The first item starts at 0.
  """
  @spec timeline([item]) :: [item]
  def timeline(items) do
    {placed, _} =
      Enum.map_reduce(items, nil, fn item, prev ->
        placed = Map.put(item, :start_ms, start_for(item, prev))
        {placed, placed}
      end)

    placed
  end

  defp start_for(_item, nil), do: 0

  defp start_for(item, prev) do
    prev_end = prev.start_ms + prev.duration_ms

    case item.gap_ms do
      nil ->
        prev_end + @default_gap_ms

      gap when gap >= 0 ->
        prev_end + gap

      gap ->
        if different_speakers?(prev, item) do
          max(prev.start_ms, prev_end - min(-gap, @max_overlap_ms))
        else
          prev_end + @same_speaker_gap_ms
        end
    end
  end

  defp different_speakers?(%{speaker: a}, %{speaker: b}),
    do: not is_nil(a) and not is_nil(b) and a != b

  @doc "End of the timeline in ms."
  def total_ms(placed),
    do: placed |> Enum.map(&(&1.start_ms + &1.duration_ms)) |> Enum.max(fn -> 0 end)

  # --- mixing -------------------------------------------------------------

  @doc """
  Mix `items` (already placed with `timeline/1`) into an MP3 at `out_path` with `metadata`
  (`%{title:, album:, artist:, track:, comment:}`) and the cover at `cover_path`.
  """
  @spec render([item], Path.t(), map(), Path.t()) :: {:ok, map()} | {:error, String.t()}
  def render([], _cover, _meta, _out),
    do: {:error, "There is nothing to stitch: no recorded lines."}

  def render(items, cover_path, meta, out_path) do
    work = Path.join(Paths.dir("tmp"), "stitch-#{System.unique_integer([:positive])}")
    File.mkdir_p!(work)

    try do
      inputs = Enum.flat_map(items, &["-i", &1.path])
      graph = mix_graph(items)

      with {:ok, measured} <- measure(work, inputs, graph),
           :ok <- encode(work, items, inputs, graph, measured, cover_path, meta, out_path) do
        {:ok, %{measured: measured}}
      end
    after
      File.rm_rf(work)
    end
  end

  @rate 44_100

  @doc """
  Assign placed items to as few tracks as possible so that no two items on a track overlap.
  Typically 1 to 3 tracks. Returns a list of tracks, each a list of items in start order.
  """
  @spec tracks([item]) :: [[item]]
  def tracks(placed) do
    placed
    |> Enum.reduce([], fn item, tracks ->
      case Enum.find_index(tracks, fn {end_ms, _} -> end_ms <= item.start_ms end) do
        nil ->
          tracks ++ [{item.start_ms + item.duration_ms, [item]}]

        i ->
          List.update_at(tracks, i, fn {_, items} ->
            {item.start_ms + item.duration_ms, [item | items]}
          end)
      end
    end)
    |> Enum.map(fn {_, items} -> Enum.reverse(items) end)
  end

  @doc false
  # Each track is silence + clip + silence + clip ... joined with `concat`; the tracks are
  # then summed with `amix`. Work is linear in the episode length, not in lines x length.
  # Each clip is padded or cut to exactly its stored length and each gap is whole samples,
  # so positions are exact. `items` need `:input` (the -i index) added by `render/4`.
  def mix_graph(items) do
    indexed = items |> Enum.with_index() |> Enum.map(fn {item, i} -> Map.put(item, :input, i) end)
    tracks = tracks(indexed)

    {track_lines, labels} =
      tracks
      |> Enum.with_index()
      |> Enum.map(fn {track, t} -> track_graph(track, t) end)
      |> Enum.unzip()

    mix =
      case labels do
        [only] -> "#{only}anull[mix]"
        many -> "#{Enum.join(many)}amix=inputs=#{length(many)}:normalize=0:duration=longest[mix]"
      end

    Enum.join(List.flatten(track_lines) ++ [mix], ";\n")
  end

  @fmt "aformat=sample_fmts=fltp:channel_layouts=stereo"

  defp track_graph(track, t) do
    {parts, _cursor} =
      Enum.map_reduce(track, 0, fn item, cursor ->
        start = samples(item.start_ms)
        len = samples(item.duration_ms)
        gap = max(start - cursor, 0)
        i = item.input

        clip =
          "[#{i}:a]aresample=#{@rate},#{@fmt},apad=whole_len=#{len},atrim=end_sample=#{len}[c#{i}]"

        {segment, labels} =
          if gap > 0 do
            {["anullsrc=r=#{@rate}:cl=stereo,#{@fmt},atrim=end_sample=#{gap}[g#{i}]", clip],
             "[g#{i}][c#{i}]"}
          else
            {[clip], "[c#{i}]"}
          end

        {{segment, labels}, max(start, cursor) + len}
      end)

    segments = Enum.flat_map(parts, &elem(&1, 0))
    labels = Enum.map_join(parts, "", &elem(&1, 1))
    out = "[t#{t}]"
    {segments ++ ["#{labels}concat=n=#{count_labels(labels)}:v=0:a=1#{out}"], out}
  end

  defp count_labels(labels), do: labels |> String.graphemes() |> Enum.count(&(&1 == "["))
  defp samples(ms), do: round(ms * @rate / 1000)

  defp measure(work, inputs, graph) do
    script = Path.join(work, "pass1.txt")

    File.write!(
      script,
      graph <>
        ";\n[mix]loudnorm=I=#{@target_lufs}:TP=#{@target_tp}:LRA=11:print_format=json[out]\n"
    )

    with {:ok, out} <-
           FFmpeg.run(
             ["-loglevel", "info"] ++
               inputs ++ ["-filter_complex_script", script, "-map", "[out]", "-f", "null", "-"]
           ) do
      parse_measurement(out)
    end
  end

  defp parse_measurement(output) do
    with [json] <- Regex.run(~r/\{[^{}]*"input_i"[^{}]*\}/s, output, capture: :first),
         {:ok, map} <- Jason.decode(json),
         {:ok, i} <- num(map["input_i"]),
         {:ok, tp} <- num(map["input_tp"]),
         {:ok, lra} <- num(map["input_lra"]),
         {:ok, thresh} <- num(map["input_thresh"]),
         {:ok, offset} <- num(map["target_offset"]) do
      {:ok, %{i: i, tp: tp, lra: lra, thresh: thresh, offset: offset}}
    else
      _ -> {:error, "Could not measure the loudness. Is the audio silent?"}
    end
  end

  defp num(v) when is_binary(v) do
    case Float.parse(v) do
      {f, _} when f > -1.0e6 and f < 1.0e6 -> {:ok, f}
      _ -> :error
    end
  end

  defp num(_), do: :error

  defp encode(work, items, inputs, graph, m, cover_path, meta, out_path) do
    n = length(items)
    script = Path.join(work, "pass2.txt")
    meta_file = Path.join(work, "meta.txt")

    ln =
      "loudnorm=I=#{@target_lufs}:TP=#{@target_tp}:LRA=11:" <>
        "measured_I=#{m.i}:measured_TP=#{m.tp}:measured_LRA=#{m.lra}:measured_thresh=#{m.thresh}:" <>
        "offset=#{m.offset}:linear=true,aresample=44100,aformat=sample_fmts=fltp:channel_layouts=stereo"

    File.write!(script, graph <> ";\n[mix]#{ln}[out]\n")
    File.write!(meta_file, ffmetadata(meta))

    args =
      inputs ++
        ["-i", cover_path, "-f", "ffmetadata", "-i", meta_file] ++
        [
          "-filter_complex_script",
          script,
          "-map",
          "[out]",
          "-map",
          "#{n}:v",
          "-map_metadata",
          "#{n + 1}",
          "-c:a",
          "libmp3lame",
          "-b:a",
          "128k",
          "-ar",
          "44100",
          "-ac",
          "2",
          "-c:v",
          "copy",
          "-id3v2_version",
          "3",
          "-write_id3v1",
          "0",
          "-metadata:s:v",
          "title=Album cover",
          "-metadata:s:v",
          "comment=Cover (front)",
          "-disposition:v",
          "attached_pic",
          out_path
        ]

    case FFmpeg.run(args) do
      {:ok, _} -> :ok
      {:error, _} = error -> error
    end
  end

  @doc false
  def ffmetadata(meta) do
    body =
      [:title, :album, :artist, :track, :comment]
      |> Enum.flat_map(fn key ->
        case Map.get(meta, key) do
          nil -> []
          "" -> []
          v -> ["#{key}=#{meta_escape(to_string(v))}"]
        end
      end)

    Enum.join([";FFMETADATA1" | body], "\n") <> "\n"
  end

  defp meta_escape(s) do
    s
    |> String.replace("\r\n", "\n")
    |> String.replace(~r/([=;#\\\n])/, "\\\\\\1")
  end
end
