defmodule Promptly.AI.OpenAI do
  @moduledoc """
  `Promptly.AI.Client` for any OpenAI-compatible endpoint.

  * `chat/3` -> `POST {ai_base_url}/chat/completions` with `Authorization: Bearer <key>`
    (header omitted when no key is set, for local servers).
  * `models/1` -> `GET {ai_base_url}/models`.

  Response formats (`opts[:format]`):

    * `:json_schema` -> `response_format: {type: "json_schema", json_schema: {name, strict, schema}}`
      (needs `opts[:schema]`, optional `opts[:schema_name]`)
    * `:json_object` -> `response_format: {type: "json_object"}`
    * `:text` -> no `response_format`

  `finish_reason` is passed through, so callers can detect truncation (`"length"`).

  Errors: `{:error, {:http, status, message}}`, `{:error, {:transport, reason}}`,
  `{:error, {:refusal, text}}`, `{:error, :empty_response}`, `{:error, :bad_response}`.
  The API key is never part of an error.

  Extra `Req` options (tests use `plug: {Req.Test, Promptly.AI.OpenAI}`) come from
  `config :promptly, :ai_req_options`.
  """
  @behaviour Promptly.AI.Client

  alias Promptly.Settings.Setting

  @receive_timeout 300_000

  @impl true
  def chat(%Setting{} = settings, messages, opts \\ []) do
    format = Keyword.get(opts, :format, :text)

    with {:ok, body} <- build_body(settings, messages, format, opts),
         {:ok, %{status: 200, body: raw}} <-
           request(settings, :post, "/chat/completions", json: body) do
      parse_chat(raw)
    else
      {:ok, %{status: status, body: raw}} -> {:error, {:http, status, error_message(raw)}}
      {:error, _} = error -> error
    end
  end

  @impl true
  def models(%Setting{} = settings) do
    case request(settings, :get, "/models", []) do
      {:ok, %{status: 200, body: raw}} -> parse_models(raw)
      {:ok, %{status: status, body: raw}} -> {:error, {:http, status, error_message(raw)}}
      {:error, _} = error -> error
    end
  end

  @doc false
  def build_body(%Setting{} = settings, messages, format, opts) do
    base = %{model: settings.ai_model, messages: messages}

    case format do
      :text ->
        {:ok, base}

      :json_object ->
        {:ok, Map.put(base, :response_format, %{type: "json_object"})}

      :json_schema ->
        case Keyword.fetch(opts, :schema) do
          {:ok, schema} ->
            {:ok,
             Map.put(base, :response_format, %{
               type: "json_schema",
               json_schema: %{
                 name: Keyword.get(opts, :schema_name, "response"),
                 strict: true,
                 schema: schema
               }
             })}

          :error ->
            {:error, :missing_schema}
        end

      other ->
        {:error, {:unknown_format, other}}
    end
  end

  defp request(%Setting{} = settings, method, path, extra) do
    base = String.trim_trailing(settings.ai_base_url || "", "/")

    if base == "" do
      {:error, :no_base_url}
    else
      auth = if blank?(settings.ai_api_key), do: [], else: [auth: {:bearer, settings.ai_api_key}]

      defaults = [
        method: method,
        url: base <> path,
        decode_body: false,
        receive_timeout: @receive_timeout,
        retry: :transient,
        max_retries: 1
      ]

      opts =
        defaults
        |> Keyword.merge(auth)
        |> Keyword.merge(extra)
        |> Keyword.merge(Application.get_env(:promptly, :ai_req_options, []))

      case Req.request(opts) do
        {:ok, resp} -> {:ok, resp}
        {:error, %{reason: reason}} -> {:error, {:transport, reason}}
        {:error, other} -> {:error, {:transport, other}}
      end
    end
  end

  defp parse_chat(raw) do
    with {:ok, %{"choices" => [choice | _]}} <- Jason.decode(raw),
         %{} = message <- choice["message"] do
      finish = choice["finish_reason"]

      case content_text(message["content"]) do
        text when is_binary(text) and text != "" ->
          {:ok, %{content: text, raw: raw, finish_reason: finish}}

        _ ->
          cond do
            is_binary(message["refusal"]) and message["refusal"] != "" ->
              {:error, {:refusal, message["refusal"]}}

            # a truncated reply with no text still needs to be seen as truncated
            finish == "length" ->
              {:ok, %{content: "", raw: raw, finish_reason: finish}}

            true ->
              {:error, :empty_response}
          end
      end
    else
      _ -> {:error, :bad_response}
    end
  end

  defp content_text(text) when is_binary(text), do: text

  defp content_text(parts) when is_list(parts) do
    parts
    |> Enum.map(fn
      %{"text" => t} when is_binary(t) -> t
      t when is_binary(t) -> t
      _ -> ""
    end)
    |> Enum.join()
  end

  defp content_text(_), do: nil

  defp parse_models(raw) do
    case Jason.decode(raw) do
      {:ok, %{"data" => list}} when is_list(list) -> {:ok, model_ids(list)}
      {:ok, %{"models" => list}} when is_list(list) -> {:ok, model_ids(list)}
      {:ok, list} when is_list(list) -> {:ok, model_ids(list)}
      _ -> {:error, :bad_response}
    end
  end

  defp model_ids(list) do
    list
    |> Enum.flat_map(fn
      %{"id" => id} when is_binary(id) -> [id]
      %{"name" => id} when is_binary(id) -> [id]
      id when is_binary(id) -> [id]
      _ -> []
    end)
    |> Enum.uniq()
    |> Enum.sort()
  end

  defp error_message(raw) when is_binary(raw) do
    case Jason.decode(raw) do
      {:ok, %{"error" => %{"message" => m}}} when is_binary(m) -> m
      {:ok, %{"error" => m}} when is_binary(m) -> m
      {:ok, %{"message" => m}} when is_binary(m) -> m
      _ -> String.slice(raw, 0, 300)
    end
  end

  defp error_message(other), do: inspect(other, limit: 5)

  defp blank?(v), do: is_nil(v) or String.trim(v) == ""
end
