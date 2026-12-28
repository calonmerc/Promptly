defmodule Promptly.AudioHelpers do
  @moduledoc "Tiny test audio made with ffmpeg at test time. Nothing is stored in git."

  @doc "A mono 22.05 kHz 16-bit WAV of `duration_ms` as bytes."
  def wav_binary(duration_ms, freq \\ 440) do
    path = Path.join(System.tmp_dir!(), "promptly-test-#{System.unique_integer([:positive])}.wav")

    {_, 0} =
      System.cmd(
        "ffmpeg",
        ~w(-hide_banner -loglevel error -y -f lavfi -i) ++
          ["sine=frequency=#{freq}:duration=#{duration_ms / 1000}:sample_rate=22050"] ++
          ~w(-c:a pcm_s16le -ac 1) ++ [path],
        stderr_to_stdout: true
      )

    bytes = File.read!(path)
    File.rm!(path)
    bytes
  end

  @doc "Write a WAV into `dir` and return its path."
  def wav_file(dir, name, duration_ms, freq \\ 440) do
    File.mkdir_p!(dir)
    path = Path.join(dir, name)
    File.write!(path, wav_binary(duration_ms, freq))
    path
  end

  @doc "ffprobe JSON as a map."
  def probe!(path) do
    {out, 0} =
      System.cmd("ffprobe", ~w(-v error -show_format -show_streams -of json) ++ [path])

    Jason.decode!(out)
  end

  @doc "Integrated loudness (LUFS) and true peak (dBTP) of a file via ffmpeg ebur128."
  def loudness!(path) do
    {out, _} =
      System.cmd(
        "ffmpeg",
        ~w(-hide_banner -nostats -i) ++ [path] ++ ~w(-af ebur128=peak=true -f null -),
        stderr_to_stdout: true
      )

    summary = out |> String.split("Summary:") |> List.last()
    [_, i] = Regex.run(~r/I:\s+(-?[\d.]+) LUFS/, summary)
    [_, tp] = Regex.run(~r/Peak:\s+(-?[\d.]+) dBFS/, summary)
    %{lufs: String.to_float(i), true_peak: String.to_float(tp)}
  end
end

defmodule Promptly.RenderingCase do
  @moduledoc "Case template for rendering tests: sandbox, isolated data dir, Mox, fixtures."
  use ExUnit.CaseTemplate

  using do
    quote do
      use Oban.Testing,
        repo: Promptly.Repo,
        engine: Oban.Engines.Lite,
        notifier: Oban.Notifiers.Isolated

      import Mox
      import Ecto.Query
      import Promptly.RenderingCase
      import Promptly.AudioHelpers
      alias Promptly.Repo
      setup :verify_on_exit!
    end
  end

  setup tags do
    Promptly.DataCase.setup_sandbox(tags)

    for {{Promptly.Rendering, :progress, _} = key, _} <- :persistent_term.get(),
        do: :persistent_term.erase(key)

    dir = Path.join(System.tmp_dir!(), "promptly-rt-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    old = Application.get_env(:promptly, :data_dir)
    Application.put_env(:promptly, :data_dir, dir)
    Application.put_env(:promptly, :render_sleep, fn ms -> send(self(), {:slept, ms}) end)

    on_exit(fn ->
      Application.put_env(:promptly, :data_dir, old)
      Application.delete_env(:promptly, :render_sleep)
      File.rm_rf(dir)
    end)

    {:ok, data_dir: dir}
  end

  alias Promptly.Repo
  alias Promptly.Episodes.{Character, Episode, Line}
  alias Promptly.Library.Clip
  alias Promptly.Shows.Show

  def insert_show(attrs \\ %{}) do
    %Show{}
    |> Show.changeset(
      Map.merge(
        %{
          name: "Backyard Astronomy",
          slug: "ba-#{System.unique_integer([:positive])}",
          author: "Mara & Theo",
          cover_style: "midnight"
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  def insert_clip(attrs \\ %{}) do
    %Clip{}
    |> Clip.changeset(
      Map.merge(
        %{name: "clip-#{System.unique_integer([:positive])}", kind: "sfx", file: "x.wav"},
        attrs
      )
    )
    |> Repo.insert!()
  end

  def insert_episode(attrs \\ %{}) do
    %Episode{}
    |> Episode.changeset(
      Map.merge(
        %{
          title: "Choosing First Binoculars",
          number: 3,
          show_notes: "Notes line one.\nLine two; with = signs",
          source_script: "Mara: Hi",
          status: "draft"
        },
        attrs
      )
    )
    |> Repo.insert!()
  end

  def insert_character(episode, name, voice_id) do
    %Character{}
    |> Character.changeset(%{name: name, voice_id: voice_id, episode_id: episode.id})
    |> Repo.insert!()
  end

  def insert_line(episode, position, attrs) do
    base = %{episode_id: episode.id, position: position, kind: "speech", gap_ms: 300}
    %Line{} |> Line.changeset(Map.merge(base, attrs)) |> Repo.insert!()
  end

  def speech(episode, position, character, text, attrs \\ %{}) do
    insert_line(
      episode,
      position,
      Map.merge(%{character_id: character.id, spoken_text: text, source_text: text}, attrs)
    )
  end
end
