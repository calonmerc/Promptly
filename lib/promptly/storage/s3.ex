defmodule Promptly.Storage.S3 do
  @moduledoc """
  S3-compatible object storage over plain HTTP with AWS Signature V4 (Req's `:aws_sigv4`).

  * Path-style addressing: `<endpoint>/<bucket>/<prefix>/<key>`. Works with AWS, MinIO, R2,
    Backblaze, Wasabi and similar. `s3_endpoint` may include a scheme; without one `https://`
    is assumed.
  * No ACLs are sent. The bucket (or the CDN/proxy in front of it) must serve objects
    anonymously at `s3_public_base_url`, including HEAD and byte-range requests.
  * `s3_prefix` is applied to every key, for uploads and public URLs alike.
  * Keys may only contain `A-Z a-z 0-9 . _ - /` (Apple Podcasts wants ASCII-only URLs).
  * Files up to 8 MiB are read into memory and signed with their payload hash. Larger files
    are streamed with an explicit `content-length` and `UNSIGNED-PAYLOAD`.

  Tests can set `config :promptly, :s3_req_options, plug: {Req.Test, Promptly.Storage.S3}` (the
  options are merged into every request).
  """
  @behaviour Promptly.Storage.ObjectStorage

  alias Promptly.Settings
  alias Promptly.Settings.Setting

  @stream_threshold 8 * 1024 * 1024
  @key_pattern ~r/\A[A-Za-z0-9._\-\/]+\z/

  @impl true
  def put(%Setting{} = s, key, body, content_type) do
    with :ok <- ready(s),
         {:ok, url} <- object_url(s, key),
         {:ok, body, length} <- prepare_body(body) do
      case request(s, :put,
             url: url,
             body: body,
             headers: [{"content-type", content_type}, {"content-length", to_string(length)}]
           ) do
        {:ok, %{status: status}} when status in 200..299 -> :ok
        other -> error(other)
      end
    end
  end

  @impl true
  def delete(%Setting{} = s, key) do
    with :ok <- ready(s), {:ok, url} <- object_url(s, key) do
      case request(s, :delete, url: url) do
        {:ok, %{status: status}} when status in 200..299 or status == 404 -> :ok
        other -> error(other)
      end
    end
  end

  @impl true
  def head(%Setting{} = s, key) do
    with :ok <- ready(s), {:ok, url} <- object_url(s, key) do
      case request(s, :head, url: url) do
        {:ok, %{status: 200} = resp} ->
          case Req.Response.get_header(resp, "content-length") do
            [len | _] -> {:ok, %{size: String.to_integer(len)}}
            [] -> {:error, :no_content_length}
          end

        {:ok, %{status: 404}} ->
          {:error, :not_found}

        other ->
          error(other)
      end
    end
  end

  @impl true
  def public_url(%Setting{} = s, key) do
    base = String.trim_trailing(s.s3_public_base_url || "", "/")
    base <> "/" <> full_key(s, key)
  end

  @doc "The object key with the configured prefix applied (no leading or trailing slash)."
  def full_key(%Setting{} = s, key) do
    [s.s3_prefix, key]
    |> Enum.map(&String.trim(to_string(&1 || ""), "/"))
    |> Enum.reject(&(&1 == ""))
    |> Enum.join("/")
  end

  ## Internals

  defp ready(s) do
    if Settings.s3_configured?(s), do: :ok, else: {:error, :s3_not_configured}
  end

  defp object_url(s, key) do
    full = full_key(s, key)

    if Regex.match?(@key_pattern, full) and not String.contains?(full, "//") and
         not String.contains?(full, "..") do
      endpoint = String.trim(s.s3_endpoint)

      endpoint =
        if String.contains?(endpoint, "://"), do: endpoint, else: "https://" <> endpoint

      {:ok,
       String.trim_trailing(endpoint, "/") <> "/" <> String.trim(s.s3_bucket, "/") <> "/" <> full}
    else
      {:error, {:invalid_key, key}}
    end
  end

  defp prepare_body({:binary, bin}) when is_binary(bin), do: {:ok, bin, byte_size(bin)}

  defp prepare_body({:file, path}) do
    case File.stat(path) do
      {:ok, %{type: :regular, size: size}} when size <= @stream_threshold ->
        case File.read(path) do
          {:ok, bin} -> {:ok, bin, size}
          {:error, reason} -> {:error, {:file, reason}}
        end

      {:ok, %{type: :regular, size: size}} ->
        {:ok, File.stream!(path, 64 * 1024), size}

      {:ok, _} ->
        {:error, {:file, :not_regular}}

      {:error, reason} ->
        {:error, {:file, reason}}
    end
  end

  defp request(s, method, opts) do
    base = [
      method: method,
      aws_sigv4: [
        access_key_id: s.s3_access_key,
        secret_access_key: s.s3_secret_key,
        service: "s3",
        region: blank_to(s.s3_region, "us-east-1")
      ],
      receive_timeout: 300_000,
      retry: :transient,
      max_retries: 2,
      decode_body: false
    ]

    extra = Application.get_env(:promptly, :s3_req_options, [])
    Req.request(Keyword.merge(base, opts) |> Keyword.merge(extra))
  end

  defp blank_to(v, default), do: if(v in [nil, ""], do: default, else: v)

  defp error({:ok, %{status: status, body: body}}),
    do: {:error, {:http, status, body |> to_string() |> String.slice(0, 500)}}

  defp error({:error, reason}), do: {:error, reason}
  defp error(other), do: other
end
