defmodule Promptly.Rendering.FFmpeg do
  @moduledoc "Thin wrappers around `ffmpeg` and `ffprobe` with readable errors."

  @doc "Run ffmpeg. Returns `{:ok, combined_output}` or `{:error, readable_message}`."
  @spec run([String.t()]) :: {:ok, String.t()} | {:error, String.t()}
  def run(args) do
    case cmd("ffmpeg", ["-hide_banner", "-nostdin", "-nostats", "-y" | args]) do
      {out, 0} -> {:ok, out}
      {out, code} -> {:error, "ffmpeg failed (exit #{code}): #{tail(out)}"}
      :missing -> {:error, "ffmpeg is not installed"}
    end
  end

  @doc "Audio/format info from ffprobe as a decoded JSON map."
  @spec probe(Path.t()) :: {:ok, map()} | {:error, String.t()}
  def probe(path) do
    args = ["-v", "error", "-show_format", "-show_streams", "-of", "json", path]

    case cmd("ffprobe", args) do
      {out, 0} ->
        case Jason.decode(out) do
          {:ok, map} -> {:ok, map}
          _ -> {:error, "ffprobe returned unreadable output for #{Path.basename(path)}"}
        end

      {out, _} ->
        {:error, "Could not read audio file #{Path.basename(path)}: #{tail(out)}"}

      :missing ->
        {:error, "ffprobe is not installed"}
    end
  end

  @doc "Duration in whole milliseconds."
  @spec duration_ms(Path.t()) :: {:ok, non_neg_integer()} | {:error, String.t()}
  def duration_ms(path) do
    case wav_duration_ms(path) do
      {:ok, ms} -> {:ok, ms}
      :error -> probe_duration_ms(path)
    end
  end

  # Reading the WAV header is much faster than starting ffprobe (matters at 300+ lines).
  defp wav_duration_ms(path) do
    with {:ok, size} <- file_size(path),
         {:ok, io} <- File.open(path, [:read, :binary]),
         head = IO.binread(io, 4096),
         :ok = File.close(io),
         <<"RIFF", _::32, "WAVE", chunks::binary>> <- head,
         {:ok, byte_rate, data_bytes, data_offset} <- wav_chunks(chunks, 12, nil) do
      bytes =
        if data_bytes in [0, 0xFFFFFFFF] or data_offset + data_bytes > size,
          do: size - data_offset,
          else: data_bytes

      if byte_rate > 0 and bytes > 0, do: {:ok, round(bytes * 1000 / byte_rate)}, else: :error
    else
      _ -> :error
    end
  end

  defp file_size(path) do
    case File.stat(path) do
      {:ok, %{size: size}} -> {:ok, size}
      _ -> :error
    end
  end

  defp wav_chunks(<<"fmt ", len::little-32, rest::binary>>, off, _rate) do
    case rest do
      <<_fmt::binary-size(8), byte_rate::little-32, _::binary>> ->
        skip = len + rem(len, 2)

        case rest do
          <<_::binary-size(skip), next::binary>> -> wav_chunks(next, off + 8 + skip, byte_rate)
          _ -> :error
        end

      _ ->
        :error
    end
  end

  defp wav_chunks(<<"data", len::little-32, _::binary>>, off, rate) when is_integer(rate),
    do: {:ok, rate, len, off + 8}

  defp wav_chunks(<<_id::binary-size(4), len::little-32, rest::binary>>, off, rate) do
    skip = len + rem(len, 2)

    case rest do
      <<_::binary-size(skip), next::binary>> -> wav_chunks(next, off + 8 + skip, rate)
      _ -> :error
    end
  end

  defp wav_chunks(_, _, _), do: :error

  defp probe_duration_ms(path) do
    with {:ok, %{"format" => %{"duration" => d}}} <- probe(path),
         {secs, _} <- Float.parse(d) do
      {:ok, round(secs * 1000)}
    else
      {:error, _} = error -> error
      _ -> {:error, "Could not read the length of #{Path.basename(path)}"}
    end
  end

  defp cmd(bin, args) do
    System.cmd(bin, args, stderr_to_stdout: true)
  rescue
    ErlangError -> :missing
  end

  defp tail(out) do
    out |> String.trim() |> String.slice(-700, 700)
  end
end
