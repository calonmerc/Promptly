defmodule Promptly.TTS.Client do
  @moduledoc """
  Behaviour for the Faster Qwen3-TTS Studio. See `docs/studio-api.md`.
  """
  alias Promptly.Settings.Setting

  @type voice :: %{
          id: String.t(),
          name: String.t(),
          description: String.t(),
          language: String.t(),
          audio_url: String.t() | nil
        }

  @type speak_error ::
          {:rate_limited, retry_after_seconds :: non_neg_integer()}
          | {:out_of_memory, String.t()}
          | {:http, status :: integer(), body :: String.t()}
          | {:transport, term()}

  @callback voices(Setting.t()) :: {:ok, [voice]} | {:error, term()}

  @doc """
  Synthesize one chunk (at most 4096 chars). `req` has `:voice`, `:input`, `:instructions`
  (string or nil) and `:seed`. Returns WAV bytes.
  """
  @callback speak(Setting.t(), req :: map()) :: {:ok, binary()} | {:error, speak_error}

  @doc "Connectivity check against the Studio."
  @callback status(Setting.t()) :: :ok | {:error, term()}

  def impl, do: Application.get_env(:promptly, :tts_client, Promptly.TTS.Studio)
end
