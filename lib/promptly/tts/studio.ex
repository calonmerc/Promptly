defmodule Promptly.TTS.Studio do
  @moduledoc """
  Client for the Faster Qwen3-TTS Studio. Shapes are documented (and verified against the live
  `/openapi.json`) in `docs/studio-api.md`.

  Tests plug a stub in through `Application.put_env(:promptly, :studio_req_options, plug: ...)`.
  """
  @behaviour Promptly.TTS.Client

  alias Promptly.Settings.Setting

  @max_input 4096
  @max_instructions 2000
  @receive_timeout :timer.minutes(10)
  @default_retry_after 5

  @impl true
  def voices(%Setting{} = s) do
    case request(s, :get, "/tts/voice-profiles", receive_timeout: 30_000) do
      {:ok, %Req.Response{status: 200, body: %{"data" => list}}} when is_list(list) ->
        {:ok, list |> Enum.filter(&is_map/1) |> Enum.map(&voice/1)}

      {:ok, %Req.Response{status: 200}} ->
        {:error, :unexpected_response}

      other ->
        error(other)
    end
  end

  @impl true
  def speak(%Setting{} = s, req) when is_map(req) do
    input = Map.get(req, :input) || ""
    voice = Map.get(req, :voice)

    cond do
      String.trim(input) == "" ->
        {:error, {:http, 422, "input is empty"}}

      length(String.to_charlist(input)) > @max_input ->
        {:error, {:http, 422, "input is longer than #{@max_input} characters"}}

      voice in [nil, ""] ->
        {:error, {:http, 422, "voice is missing"}}

      true ->
        do_speak(s, req, input, voice)
    end
  end

  @impl true
  def status(%Setting{} = s) do
    case request(s, :get, "/tts/status", receive_timeout: 10_000) do
      {:ok, %Req.Response{status: 200}} -> :ok
      other -> error(other)
    end
  end

  defp do_speak(s, req, input, voice) do
    body =
      %{
        model: present(s.studio_model) || "auto",
        voice: voice,
        input: input,
        response_format: "wav"
      }
      |> put_if(:instructions, instructions(req[:instructions]))
      |> put_if(:seed, req[:seed])

    case request(s, :post, "/v1/audio/speech",
           json: body,
           decode_body: false,
           receive_timeout: @receive_timeout
         ) do
      {:ok, %Req.Response{status: 200, body: wav}} when is_binary(wav) and wav != "" ->
        {:ok, wav}

      {:ok, %Req.Response{status: 429} = resp} ->
        {:error, {:rate_limited, retry_after(resp)}}

      {:ok, %Req.Response{status: status, body: resp_body}} ->
        text = body_text(resp_body)

        if oom?(text),
          do: {:error, {:out_of_memory, message(text)}},
          else: {:error, {:http, status, text}}

      {:error, reason} ->
        {:error, {:transport, reason}}
    end
  end

  defp request(%Setting{studio_url: url} = s, method, path, opts) do
    if present(url) == nil do
      {:error, :studio_url_not_set}
    else
      base = [
        base_url: String.trim_trailing(url, "/"),
        url: path,
        method: method,
        retry: false,
        auth: auth(s)
      ]

      extra = Application.get_env(:promptly, :studio_req_options, [])

      base
      |> Keyword.merge(opts)
      |> Keyword.merge(extra)
      |> Keyword.reject(fn {_k, v} -> is_nil(v) end)
      |> Req.request()
    end
  end

  defp auth(%Setting{studio_api_key: key}) do
    case present(key) do
      nil -> nil
      key -> {:bearer, key}
    end
  end

  defp voice(p) do
    %{
      id: to_string(p["id"]),
      name: to_string(p["name"] || ""),
      description: to_string(p["description"] || ""),
      language: to_string(p["language"] || ""),
      audio_url: p["audio_url"]
    }
  end

  defp instructions(nil), do: nil

  defp instructions(text) when is_binary(text) do
    case String.trim(text) do
      "" -> nil
      t -> String.slice(t, 0, @max_instructions)
    end
  end

  defp retry_after(resp) do
    with [value | _] <- Req.Response.get_header(resp, "retry-after"),
         {seconds, _} when seconds >= 0 <- Integer.parse(String.trim(value)) do
      seconds
    else
      _ -> @default_retry_after
    end
  end

  defp error({:error, %{__exception__: true} = e}), do: {:error, {:transport, e}}
  defp error({:error, reason}), do: {:error, reason}

  defp error({:ok, %Req.Response{status: status, body: body}}) do
    text = body_text(body)

    if oom?(text),
      do: {:error, {:out_of_memory, message(text)}},
      else: {:error, {:http, status, text}}
  end

  defp body_text(body) when is_binary(body), do: body |> String.slice(0, 4000)
  defp body_text(body) when is_map(body) or is_list(body), do: Jason.encode!(body)
  defp body_text(nil), do: ""
  defp body_text(other), do: inspect(other)

  defp oom?(text), do: Regex.match?(~r/out of memory|\bCUDA\b/i, text)

  # Pull the human message out of {"error": {"message": ...}} when the body is that JSON.
  defp message(text) do
    case Jason.decode(text) do
      {:ok, %{"error" => %{"message" => m}}} when is_binary(m) -> m
      _ -> text
    end
  end

  defp put_if(map, _key, nil), do: map
  defp put_if(map, key, value), do: Map.put(map, key, value)

  defp present(nil), do: nil
  defp present(v) when is_binary(v), do: if(String.trim(v) == "", do: nil, else: v)
end
