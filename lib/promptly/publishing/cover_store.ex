defmodule Promptly.Publishing.CoverStore do
  @moduledoc """
  Remembers the object key of each feed's channel cover (`"show:<id>"` or `"one_offs"`) in
  `DATA_DIR/feed_covers.json`, so no schema change is needed. Written atomically.
  """
  alias Promptly.Paths

  def get(scope), do: Map.get(read(), scope)

  def put(scope, key), do: write(Map.put(read(), scope, key))

  def delete(scope), do: write(Map.delete(read(), scope))

  defp path, do: Path.join(Paths.data_dir(), "feed_covers.json")

  defp read do
    with {:ok, bin} <- File.read(path()),
         {:ok, map} when is_map(map) <- Jason.decode(bin) do
      map
    else
      _ -> %{}
    end
  end

  defp write(map) do
    File.mkdir_p!(Paths.data_dir())
    tmp = path() <> ".tmp"
    File.write!(tmp, Jason.encode!(map))
    File.rename!(tmp, path())
    :ok
  end
end
