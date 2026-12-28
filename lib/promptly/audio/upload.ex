defmodule Promptly.Audio.Upload do
  @moduledoc "Audio source for uploaded clips: the file lives under `Promptly.Paths` (`clips`)."
  @behaviour Promptly.Audio.Source

  alias Promptly.Library.Clip
  alias Promptly.Paths

  @impl true
  def path(%Clip{file: file}) when is_binary(file) and file != "" do
    full = Paths.join("clips", Path.basename(file))
    if File.regular?(full), do: {:ok, Path.expand(full)}, else: {:error, :enoent}
  end

  def path(%Clip{}), do: {:error, :no_file}
end
