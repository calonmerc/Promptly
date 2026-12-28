defmodule PromptlyWeb.MediaController do
  @moduledoc """
  Serves recordings, versions, covers and clips from `DATA_DIR`, and proxies Studio voice samples.

  Supports single HTTP byte ranges (audio players need them to seek). File names come from the
  database and are reduced with `Path.basename/1`, so nothing outside the folder can be read.
  """
  use PromptlyWeb, :controller

  import Ecto.Query, only: [from: 2]

  alias Promptly.{Paths, Repo, Settings}
  alias Promptly.Library.Clip
  alias Promptly.Rendering.{Recording, Version}

  @kinds ~w(recordings versions clips covers voices)

  def show(conn, %{"kind" => "voices", "id" => id}), do: voice(conn, id)

  def show(conn, %{"kind" => kind, "id" => id}) when kind in @kinds do
    with {int, ""} <- Integer.parse(id),
         {dir, file} when is_binary(file) and file != "" <- lookup(kind, int),
         path = Path.join(Paths.dir(dir), Path.basename(file)),
         {:ok, %File.Stat{type: :regular, size: size}} <- File.stat(path) do
      serve(conn, content_type(path), size, fn offset, len ->
        {:file, path, offset, len}
      end)
    else
      _ -> not_found(conn)
    end
  end

  def show(conn, _params), do: not_found(conn)

  defp lookup("recordings", id),
    do: {"recordings", Repo.one(from r in Recording, where: r.id == ^id, select: r.file)}

  defp lookup("versions", id),
    do: {"versions", Repo.one(from v in Version, where: v.id == ^id, select: v.mp3_file)}

  defp lookup("covers", id),
    do: {"versions", Repo.one(from v in Version, where: v.id == ^id, select: v.cover_file)}

  defp lookup("clips", id),
    do: {"clips", Repo.one(from c in Clip, where: c.id == ^id, select: c.file)}

  # Voice samples live in the Studio; fetch and relay them.
  defp voice(conn, id) do
    settings = Settings.get()

    if Regex.match?(~r/\A[A-Za-z0-9_-]+\z/, id) and is_binary(settings.studio_url) and
         settings.studio_url != "" do
      url = String.trim_trailing(settings.studio_url, "/") <> "/studio/voices/#{id}/audio"

      opts =
        [url: url, receive_timeout: 30_000, retry: false, decode_body: false] ++
          auth(settings.studio_api_key) ++
          Application.get_env(:promptly, :media_req_options, [])

      case Req.get(opts) do
        {:ok, %Req.Response{status: 200, body: body} = resp} when is_binary(body) ->
          type = resp |> Req.Response.get_header("content-type") |> List.first() || "audio/wav"

          serve(conn, type, byte_size(body), fn offset, len ->
            {:binary, binary_part(body, offset, len)}
          end)

        _ ->
          not_found(conn)
      end
    else
      not_found(conn)
    end
  end

  defp auth(key) when is_binary(key) and key != "", do: [auth: {:bearer, key}]
  defp auth(_), do: []

  # `source.(offset, length)` returns {:file, path, offset, length} or {:binary, data}.
  defp serve(conn, type, size, source) do
    conn =
      conn
      |> put_resp_content_type(type, nil)
      |> put_resp_header("accept-ranges", "bytes")
      |> put_resp_header("cache-control", "no-cache")

    case parse_range(get_req_header(conn, "range"), size) do
      :full ->
        send_source(conn, 200, source.(0, size))

      {:ok, first, last} ->
        conn
        |> put_resp_header("content-range", "bytes #{first}-#{last}/#{size}")
        |> send_source(206, source.(first, last - first + 1))

      :unsatisfiable ->
        conn |> put_resp_header("content-range", "bytes */#{size}") |> send_resp(416, "")
    end
  end

  defp send_source(conn, status, {:file, path, offset, len}),
    do: send_file(conn, status, path, offset, len)

  defp send_source(conn, status, {:binary, data}), do: send_resp(conn, status, data)

  defp parse_range([header | _], size) do
    case Regex.run(~r/\Abytes=(\d*)-(\d*)\z/, String.trim(header)) do
      [_, "", ""] ->
        :full

      [_, "", suffix] ->
        suffix_range(String.to_integer(suffix), size)

      [_, first, ""] ->
        bounded(String.to_integer(first), size - 1, size)

      [_, first, last] ->
        bounded(String.to_integer(first), min(String.to_integer(last), size - 1), size)

      # Unknown units or multiple ranges: ignore the header and send everything.
      _ ->
        :full
    end
  end

  defp parse_range(_, _size), do: :full

  defp suffix_range(0, _size), do: :unsatisfiable
  defp suffix_range(_n, 0), do: :unsatisfiable
  defp suffix_range(n, size), do: {:ok, max(size - n, 0), size - 1}

  defp bounded(first, last, size) when first < size and first <= last, do: {:ok, first, last}
  defp bounded(_first, _last, _size), do: :unsatisfiable

  defp content_type(path) do
    case String.downcase(Path.extname(path)) do
      ".mp3" -> "audio/mpeg"
      ".wav" -> "audio/wav"
      ".m4a" -> "audio/mp4"
      ".ogg" -> "audio/ogg"
      ".flac" -> "audio/flac"
      ".jpg" -> "image/jpeg"
      ".jpeg" -> "image/jpeg"
      ".png" -> "image/png"
      _ -> "application/octet-stream"
    end
  end

  defp not_found(conn), do: send_resp(conn, 404, "Not found")
end
