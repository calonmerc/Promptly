defmodule Promptly.Rendering.Cover do
  @moduledoc """
  Cover art from a text template: a background style with the show name and episode title.
  Output is a JPEG (3000x3000 by default), colour, no alpha. Text is wrapped here and
  handed to ffmpeg `drawtext` through temp `textfile=` files, so nothing needs escaping.
  Font: Lato Bold (SIL OFL 1.1), bundled in `priv/fonts`.
  """
  alias Promptly.{Paths, Repo, Settings}
  alias Promptly.Rendering.FFmpeg

  @size 3000
  @preview_size 600
  @default_style "midnight"

  # name => {top-left colour, bottom-right colour, text colour}
  @styles %{
    "midnight" => {"0x0b1026", "0x2b3a8c", "0xffffff"},
    "sunrise" => {"0xff9a5a", "0xffd36e", "0x2a1608"},
    "forest" => {"0x0f3d2e", "0x3f8f5f", "0xffffff"},
    "slate" => {"0x37474f", "0x37474f", "0xffffff"},
    "ember" => {"0x3a0a08", "0xe2501c", "0xffffff"}
  }

  @doc "Names of the available styles."
  @spec styles() :: [String.t()]
  def styles, do: @styles |> Map.keys() |> Enum.sort()

  def default_style, do: @default_style

  @doc "Path of the bundled font."
  def font_path, do: Application.app_dir(:promptly, "priv/fonts/Lato-Bold.ttf")

  @doc """
  Generate the cover for an episode into `out_path` (3000x3000 JPEG).
  Uses the show's name and `cover_style`, or the one-offs title and style from Settings.
  """
  @spec generate(struct(), Path.t()) :: {:ok, Path.t()} | {:error, String.t()}
  def generate(episode, out_path) do
    {_style, show_name} = identity(episode)
    meta = Promptly.Episodes.Metadata.values(episode)
    render(meta.cover_style, show_name, meta.title, out_path, @size)
  end

  @doc "A small (600x600) JPEG preview as bytes, for the style picker or the episode page."
  @spec preview(String.t() | nil, String.t(), String.t()) ::
          {:ok, binary()} | {:error, String.t()}
  def preview(style, show_name, title) do
    out = Path.join(Paths.dir("tmp"), "preview-#{System.unique_integer([:positive])}.jpg")

    result =
      case render(style, show_name, title, out, @preview_size) do
        {:ok, _} -> File.read(out)
        {:error, _} = error -> error
      end

    File.rm(out)

    case result do
      {:error, reason} when is_atom(reason) -> {:error, "Could not read the preview: #{reason}"}
      other -> other
    end
  end

  @doc "Render with explicit values. `size` is the square edge in pixels."
  @spec render(String.t() | nil, String.t() | nil, String.t() | nil, Path.t(), pos_integer()) ::
          {:ok, Path.t()} | {:error, String.t()}
  def render(style, show_name, title, out_path, size \\ @size) do
    {c0, c1, text} = Map.get(@styles, style, @styles[@default_style])
    work = Path.join(Paths.dir("tmp"), "cover-#{System.unique_integer([:positive])}")
    File.mkdir_p!(work)
    File.mkdir_p!(Path.dirname(out_path))
    scale = size / @size

    try do
      draws =
        draw_filters(work, scale, String.trim(show_name || ""), String.trim(title || ""), text)

      # A diagonal gradient is computed on a tiny canvas and scaled up (smooth, and fast
      # at 3000x3000).
      source = "color=c=black:s=128x128:d=1:r=1"

      vf =
        Enum.join(
          ["format=gbrp", gradient_filter(c0, c1), "scale=#{size}:#{size}:flags=bicubic"] ++
            draws ++ ["format=yuvj420p"],
          ","
        )

      case FFmpeg.run([
             "-f",
             "lavfi",
             "-i",
             source,
             "-vf",
             vf,
             "-frames:v",
             "1",
             "-q:v",
             "2",
             "-pix_fmt",
             "yuvj420p",
             out_path
           ]) do
        {:ok, _} -> {:ok, out_path}
        {:error, msg} -> {:error, "Cover art failed: #{msg}"}
      end
    after
      File.rm_rf(work)
    end
  end

  # geq expression lerping c0 -> c1 along the diagonal (hex "0xRRGGBB" colours).
  defp gradient_filter(c0, c1) do
    [r0, g0, b0] = rgb(c0)
    [r1, g1, b1] = rgb(c1)
    t = "(X+Y)/(W+H-2)"

    "geq=r='#{r0}+(#{r1 - r0})*#{t}':g='#{g0}+(#{g1 - g0})*#{t}':b='#{b0}+(#{b1 - b0})*#{t}'"
  end

  defp rgb("0x" <> hex) do
    for <<c::binary-size(2) <- hex>>, do: String.to_integer(c, 16)
  end

  defp identity(episode) do
    episode = Repo.preload(episode, :show)

    case episode.show do
      nil ->
        s = Settings.get()
        {s.oneoffs_cover_style, s.oneoffs_title}

      show ->
        {show.cover_style, show.name}
    end
  end

  # --- layout -------------------------------------------------------------

  # Lato Bold averages roughly 0.56 em per character; use a safe 0.6.
  @char_em 0.6
  @margin 260

  defp draw_filters(work, scale, show_name, title, color) do
    width = @size - 2 * @margin

    {title_size, title_lines} = fit(title, width, 270, 120, 7)
    {show_size, show_lines} = fit(show_name, width, 120, 70, 2)

    title_h = length(title_lines) * title_size * 1.25
    title_y = (@size - title_h) / 2
    show_y = @margin

    lines =
      place(show_lines, show_size, show_y, color, 0.85) ++
        place(title_lines, title_size, title_y, color, 1.0)

    bar = [
      "drawbox=x=#{s((@size - 400) / 2, scale)}:y=#{s(title_y - 150, scale)}:w=#{s(400, scale)}:h=#{s(16, scale)}:color=#{color}@0.7:t=fill"
    ]

    bar_only = if title_lines == [], do: [], else: bar

    Enum.with_index(lines)
    |> Enum.map(fn {{text, size, y, alpha}, i} ->
      file = Path.join(work, "t#{i}.txt")
      File.write!(file, text)

      "drawtext=fontfile=#{esc(font_path())}:textfile=#{esc(file)}:expansion=none:fontsize=#{s(size, scale)}:" <>
        "fontcolor=#{color}@#{alpha}:x=(w-text_w)/2:y=#{s(y, scale)}"
    end)
    |> Kernel.++(bar_only)
  end

  defp place(lines, size, y0, _color, alpha) do
    lines
    |> Enum.with_index()
    |> Enum.map(fn {text, i} -> {text, size, y0 + i * size * 1.25, alpha} end)
  end

  defp s(n, scale), do: round(n * scale)

  # Largest font size (stepping down) at which the text wraps into at most max_lines lines.
  defp fit("", _width, size, _min, _max_lines), do: {size, []}

  defp fit(text, width, size, min_size, max_lines) do
    per_line = max(trunc(width / (size * @char_em)), 4)
    lines = wrap(text, per_line)

    if length(lines) <= max_lines or size <= min_size do
      {size, Enum.take(lines, max_lines)}
    else
      fit(text, width, max(size - 10, min_size), min_size, max_lines)
    end
  end

  @doc false
  def wrap(text, per_line) do
    text
    |> String.split(~r/\s+/, trim: true)
    |> Enum.flat_map(&hard_break(&1, per_line))
    |> Enum.reduce([], fn word, acc ->
      case acc do
        [cur | rest] ->
          if String.length(cur) + 1 + String.length(word) <= per_line,
            do: [cur <> " " <> word | rest],
            else: [word, cur | rest]

        [] ->
          [word]
      end
    end)
    |> Enum.reverse()
  end

  defp hard_break(word, per_line) do
    if String.length(word) <= per_line do
      [word]
    else
      {head, rest} = String.split_at(word, per_line)
      [head | hard_break(rest, per_line)]
    end
  end

  # Escape a value inside a filtergraph option.
  defp esc(path) do
    path
    |> String.replace("\\", "\\\\")
    |> String.replace(":", "\\:")
    |> String.replace("'", "\\'")
  end
end
