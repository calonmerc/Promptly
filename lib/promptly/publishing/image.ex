defmodule Promptly.Publishing.Image do
  @moduledoc "Reads the format and pixel size of a PNG or JPEG file (header only, pure Elixir)."

  @type info :: %{format: :png | :jpeg, width: pos_integer(), height: pos_integer()}

  @spec info(Path.t()) :: {:ok, info()} | {:error, :unsupported | :unreadable}
  def info(path) do
    case File.open(path, [:read, :binary]) do
      {:ok, io} ->
        try do
          parse(io)
        after
          File.close(io)
        end

      {:error, _} ->
        {:error, :unreadable}
    end
  end

  defp parse(io) do
    case IO.binread(io, 8) do
      <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A>> ->
        case IO.binread(io, 16) do
          <<_len::32, "IHDR", w::32, h::32>> -> {:ok, %{format: :png, width: w, height: h}}
          _ -> {:error, :unsupported}
        end

      <<0xFF, 0xD8, 0xFF, _::binary>> ->
        :file.position(io, 2)
        jpeg_scan(io)

      _ ->
        {:error, :unsupported}
    end
  end

  # Walk JPEG segments until a start-of-frame marker.
  defp jpeg_scan(io) do
    case IO.binread(io, 4) do
      <<0xFF, marker, _len::16>> when marker in 0xC0..0xCF and marker not in [0xC4, 0xC8, 0xCC] ->
        case IO.binread(io, 5) do
          <<_precision, h::16, w::16>> -> {:ok, %{format: :jpeg, width: w, height: h}}
          _ -> {:error, :unsupported}
        end

      <<0xFF, marker, len::16>> when marker != 0xFF and len >= 2 ->
        case :file.position(io, {:cur, len - 2}) do
          {:ok, _} -> jpeg_scan(io)
          _ -> {:error, :unsupported}
        end

      _ ->
        {:error, :unsupported}
    end
  end
end
