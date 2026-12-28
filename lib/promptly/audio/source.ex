defmodule Promptly.Audio.Source do
  @moduledoc """
  Behaviour for where cue/intro/outro audio comes from. Uploads now; AI generation later.
  """
  alias Promptly.Library.Clip

  @doc "Absolute path to a playable audio file for the clip."
  @callback path(Clip.t()) :: {:ok, Path.t()} | {:error, term()}

  def impl, do: Application.get_env(:promptly, :audio_source, Promptly.Audio.Upload)
end
