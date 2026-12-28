defmodule Promptly.Storage.ObjectStorage do
  @moduledoc "Behaviour for S3-compatible object storage."
  alias Promptly.Settings.Setting

  @doc "Upload bytes or a local file path. Key is relative; the configured prefix is applied by the implementation."
  @callback put(
              Setting.t(),
              key :: String.t(),
              {:binary, binary()} | {:file, Path.t()},
              content_type :: String.t()
            ) ::
              :ok | {:error, term()}
  @callback delete(Setting.t(), key :: String.t()) :: :ok | {:error, term()}
  @callback head(Setting.t(), key :: String.t()) :: {:ok, %{size: integer()}} | {:error, term()}
  @doc "Anonymous public URL for a key (prefix included)."
  @callback public_url(Setting.t(), key :: String.t()) :: String.t()

  def impl, do: Application.get_env(:promptly, :object_storage, Promptly.Storage.S3)
end
