defmodule Promptly.Paths do
  @moduledoc "Everything persistent lives under `DATA_DIR`."

  def data_dir, do: Application.fetch_env!(:promptly, :data_dir)

  def dir(name) when name in ~w(recordings versions clips covers tmp) do
    path = Path.join(data_dir(), name)
    File.mkdir_p!(path)
    path
  end

  def join(name, file), do: Path.join(dir(name), file)
end
