defmodule PromptlyWeb.Api.Queries do
  @moduledoc "Database lookups for the REST API."
  import Ecto.Query

  alias Promptly.{Repo, Shows}
  alias Promptly.Episodes.Episode
  alias Promptly.Publishing.Publication
  alias Promptly.Shows.Show
  alias Promptly.Voices.CastMemory

  @default_limit 50
  @max_limit 200

  @doc "A show by slug, or by id when the reference is all digits. Nil when unknown."
  def find_show(nil), do: nil

  def find_show(ref) when is_binary(ref) do
    ref = String.trim(ref)

    Repo.get_by(Show, slug: ref) ||
      case Integer.parse(ref) do
        {id, ""} -> Repo.get(Show, id)
        _ -> nil
      end
  end

  @doc """
  Episodes newest first. Params (atom keys, all optional): `:show_id`, `:one_off`, `:status`,
  `:pipeline`, `:limit` (default 50, max 200), `:offset`.
  Returns `{episodes_with_show, published_ids, meta}`.
  """
  def list_episodes(params) do
    limit = params |> Map.get(:limit) |> Kernel.||(@default_limit) |> min(@max_limit) |> max(1)
    offset = max(Map.get(params, :offset) || 0, 0)

    base =
      Enum.reduce(params, Episode, fn
        {:show_id, id}, q when not is_nil(id) -> where(q, [e], e.show_id == ^id)
        {:one_off, v}, q when is_boolean(v) -> where(q, [e], e.one_off == ^v)
        {:status, v}, q when is_binary(v) -> where(q, [e], e.status == ^v)
        {:pipeline, v}, q when is_binary(v) -> where(q, [e], e.pipeline == ^v)
        _, q -> q
      end)

    total = Repo.aggregate(base, :count)

    episodes =
      base
      |> order_by([e], desc: e.inserted_at, desc: e.id)
      |> limit(^limit)
      |> offset(^offset)
      |> preload(:show)
      |> Repo.all()

    ids = Enum.map(episodes, & &1.id)

    published =
      Repo.all(
        from p in Publication,
          where: p.episode_id in ^ids and not is_nil(p.version_id),
          select: p.episode_id
      )
      |> MapSet.new()

    {episodes, published, %{total: total, limit: limit, offset: offset}}
  end

  @doc "Every show with `:episode_count` and `:cast` (`[%{character_name, voice_id, scope}]`)."
  def list_shows do
    counts =
      Repo.all(from e in Episode, group_by: e.show_id, select: {e.show_id, count(e.id)})
      |> Map.new()

    memories =
      Repo.all(from m in CastMemory, order_by: [asc: fragment("lower(?)", m.character_name)])

    shared = for m <- memories, is_nil(m.show_id), do: m

    for show <- Shows.list_shows() do
      own = for m <- memories, m.show_id == show.id, do: m
      own_names = MapSet.new(own, &String.downcase(&1.character_name))

      inherited =
        Enum.reject(shared, &MapSet.member?(own_names, String.downcase(&1.character_name)))

      cast =
        Enum.map(own, &entry(&1, "show")) ++ Enum.map(inherited, &entry(&1, "shared"))

      %{show: show, episode_count: Map.get(counts, show.id, 0), cast: cast}
    end
  end

  defp entry(m, scope),
    do: %{character_name: m.character_name, voice_id: m.voice_id, scope: scope}
end
