defmodule Promptly.AI.Client do
  @moduledoc """
  Behaviour for an OpenAI-compatible chat endpoint. `settings` is a
  `Promptly.Settings.Setting` struct (base URL, key and model come from it).
  """
  alias Promptly.Settings.Setting

  @type format :: :json_schema | :json_object | :text
  @type chat_ok :: %{content: String.t(), raw: String.t(), finish_reason: String.t() | nil}

  @doc "Run a chat completion. `opts`: `:format` (see `t:format/0`), `:schema` (map, for :json_schema)."
  @callback chat(Setting.t(), messages :: [%{role: String.t(), content: String.t()}], keyword()) ::
              {:ok, chat_ok} | {:error, term()}

  @doc "Model ids from `GET /models`."
  @callback models(Setting.t()) :: {:ok, [String.t()]} | {:error, term()}

  def impl, do: Application.get_env(:promptly, :ai_client, Promptly.AI.OpenAI)
end
