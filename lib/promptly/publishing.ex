defmodule Promptly.Publishing do
  @moduledoc """
  Publishes episode versions to S3-compatible storage and keeps the RSS feeds current.

  Nothing here runs unless called explicitly (`publish/2`, `unpublish/1`, the cover uploads
  and `refresh_feed/1`).

  ## Object keys (all under the configured `s3_prefix`)

    * audio: `episodes/ep<episode id>/v<version number>-<8 hex of sha256>.mp3`
    * episode cover: `episodes/ep<episode id>/cover-<12 hex of sha256>.<jpg|png>`
    * channel cover: `covers/<show slug or one-offs>-<12 hex of sha256>.<jpg|png>`
    * feeds: `feeds/<show slug>.xml` and `feeds/one-offs.xml` (stable URLs)

  Every publish uses new audio and cover keys when the content changed, and the previous
  objects are deleted after the new feed is live.

  ## Feed facts

    * The GUID is a UUID generated the first time an episode is published and stored on the
      `publications` row. It survives unpublish and republish.
    * `pubDate` is the time the episode was **first published** (`publications.published_at`).
      Republishing a newer version keeps it. Unpublish clears it, so a later publish gets a new date.
    * `enclosure length` is the version's `size_bytes`.
    * The item description is the episode's show notes (falls back to summary, then title).
    * The one-offs feed holds episodes with `one_off: true` or no show.
  """
  require Logger

  import Ecto.Query

  alias Promptly.Episodes.Episode
  alias Promptly.Paths
  alias Promptly.Publishing.{Categories, CoverStore, Feed, Image, Publication}
  alias Promptly.Rendering.Version
  alias Promptly.Repo
  alias Promptly.Settings
  alias Promptly.Shows.Show
  alias Promptly.Storage.ObjectStorage

  @type scope :: Show.t() | :one_offs

  @warning "The owner email is visible in a public feed."
  def owner_email_warning, do: @warning

  ## Status and URLs

  @doc "`:unpublished` or `{:published, publication}`."
  @spec status(Episode.t() | integer()) :: :unpublished | {:published, Publication.t()}
  def status(%Episode{id: id}), do: status(id)

  def status(episode_id) when is_integer(episode_id) do
    case Repo.get_by(Publication, episode_id: episode_id) do
      %Publication{version_id: vid} = pub when not is_nil(vid) -> {:published, pub}
      _ -> :unpublished
    end
  end

  @doc "Public URL of a feed."
  @spec feed_url(scope) :: String.t()
  def feed_url(scope), do: ObjectStorage.impl().public_url(Settings.get(), feed_key(scope))

  @doc "Public URL of a published audio or cover key."
  def object_url(key), do: ObjectStorage.impl().public_url(Settings.get(), key)

  ## Publish / unpublish

  @doc """
  Publish `version_id` of `episode_id`.

  Errors: `:episode_not_found`, `:version_not_found`, `:version_not_in_episode`,
  `:private_show`, `:s3_not_configured`, `{:missing_file, path}`, `{:size_mismatch, ...}`,
  or whatever the storage returns.
  """
  @spec publish(integer(), integer()) :: {:ok, Publication.t()} | {:error, term()}
  def publish(episode_id, version_id) do
    settings = Settings.get()
    store = ObjectStorage.impl()

    with {:ok, episode} <- fetch_episode(episode_id),
         {:ok, version} <- fetch_version(episode, version_id),
         {:ok, scope} <- scope_for(episode, true),
         :ok <- check_s3(settings),
         :ok <- ensure_channel_cover(scope, settings),
         {:ok, files} <- prepare_files(episode, version) do
      existing = Repo.get_by(Publication, episode_id: episode.id)
      old_keys = keys(existing)
      new_keys = [files.audio_key, files.cover_key] |> Enum.reject(&is_nil/1)
      fresh_keys = new_keys -- old_keys

      with :ok <- upload_files(store, settings, files) do
        pub_attrs = %{
          guid: (existing && existing.guid) || Ecto.UUID.generate(),
          episode_id: episode.id,
          version_id: version.id,
          audio_key: files.audio_key,
          cover_key: files.cover_key,
          published_at:
            if(existing && existing.version_id && existing.published_at,
              do: existing.published_at,
              else: DateTime.utc_now(:second)
            )
        }

        preview = struct(Publication, pub_attrs)

        result =
          with :ok <-
                 upload_feed(
                   store,
                   settings,
                   scope,
                   items(settings, scope, {episode.id, preview})
                 ),
               {:ok, pub} <- upsert(existing, pub_attrs) do
            {:ok, pub}
          end

        case result do
          {:ok, pub} ->
            delete_keys(store, settings, old_keys -- new_keys)
            {:ok, pub}

          {:error, _} = err ->
            delete_keys(store, settings, fresh_keys)
            err
        end
      else
        {:error, _} = err ->
          delete_keys(store, settings, fresh_keys)
          err
      end
    end
  end

  @doc """
  Remove the episode from its feed, rewrite the feed and delete its objects. The `publications`
  row stays (version, keys and date cleared) so the GUID is reused if it is published again.
  """
  @spec unpublish(integer()) :: {:ok, Publication.t()} | {:error, term()}
  def unpublish(episode_id) do
    settings = Settings.get()
    store = ObjectStorage.impl()

    with {:ok, episode} <- fetch_episode(episode_id),
         {:ok, scope} <- scope_for(episode, false),
         :ok <- check_s3(settings),
         %Publication{version_id: vid} = pub when not is_nil(vid) <-
           Repo.get_by(Publication, episode_id: episode.id) || {:error, :not_published},
         :ok <- upload_feed(store, settings, scope, items(settings, scope, {episode.id, nil})),
         {:ok, cleared} <-
           upsert(pub, %{version_id: nil, audio_key: nil, cover_key: nil, published_at: nil}) do
      delete_keys(store, settings, keys(pub))
      {:ok, cleared}
    else
      %Publication{} -> {:error, :not_published}
      other -> other
    end
  end

  @doc "Rebuild and upload a feed from the current database state (e.g. after editing a show)."
  @spec refresh_feed(scope) :: :ok | {:error, term()}
  def refresh_feed(scope) do
    settings = Settings.get()

    with :ok <- check_publishable(scope),
         :ok <- check_s3(settings) do
      upload_feed(ObjectStorage.impl(), settings, scope, items(settings, scope, nil))
    end
  end

  ## Channel covers

  @doc """
  Upload the show's channel artwork (PNG or JPEG, square, 1400 to 3000 px; Apple's limits).
  The object name contains a content digest. The old file is deleted once the feed points at the
  new one.
  """
  @spec upload_show_cover(Show.t(), Path.t()) :: {:ok, String.t()} | {:error, term()}
  def upload_show_cover(%Show{} = show, path), do: upload_channel_cover(show, path)

  @spec upload_oneoffs_cover(Path.t()) :: {:ok, String.t()} | {:error, term()}
  def upload_oneoffs_cover(path), do: upload_channel_cover(:one_offs, path)

  @doc "Object key of the channel cover, if one was uploaded."
  def channel_cover_key(scope), do: CoverStore.get(scope_id(scope))

  # Apple wants channel artwork. If none was uploaded, draw one from the show's cover style.
  defp ensure_channel_cover(scope, settings) do
    if channel_cover_key(scope) || !Application.get_env(:promptly, :auto_channel_cover, true) do
      :ok
    else
      {style, name} =
        case scope do
          :one_offs -> {settings.oneoffs_cover_style, settings.oneoffs_title}
          %Show{} = show -> {show.cover_style, show.name}
        end

      path =
        Path.join(
          Promptly.Paths.dir("tmp"),
          "channel-cover-#{System.unique_integer([:positive])}.jpg"
        )

      try do
        with {:ok, _} <- Promptly.Rendering.Cover.render(style, name, nil, path),
             {:ok, _key} <- upload_channel_cover(scope, path) do
          :ok
        else
          # Missing artwork is reported by validate_feed_ready/1; it does not block publishing.
          _ -> :ok
        end
      after
        File.rm(path)
      end
    end
  end

  defp upload_channel_cover(scope, path) do
    settings = Settings.get()
    store = ObjectStorage.impl()

    with :ok <- check_publishable(scope),
         :ok <- check_s3(settings),
         {:ok, info} <- cover_info(path),
         {:ok, digest} <- digest(path, 12) do
      key = "covers/#{scope_slug(scope)}-#{digest}.#{ext(info.format)}"
      old = CoverStore.get(scope_id(scope))

      with :ok <- store.put(settings, key, {:file, path}, content_type(info.format)) do
        CoverStore.put(scope_id(scope), key)

        refreshed =
          if old != key and has_items?(scope), do: refresh_feed(scope), else: :ok

        case refreshed do
          :ok ->
            if old && old != key, do: delete_keys(store, settings, [old])
            {:ok, key}

          {:error, _} = err ->
            if old,
              do: CoverStore.put(scope_id(scope), old),
              else: CoverStore.delete(scope_id(scope))

            delete_keys(store, settings, [key])
            err
        end
      end
    end
  end

  defp cover_info(path) do
    case Image.info(path) do
      {:ok, %{width: w, height: h}} when w != h ->
        {:error, {:invalid_cover, "Cover must be square (got #{w}x#{h})."}}

      {:ok, %{width: w}} when w < 1400 or w > 3000 ->
        {:error,
         {:invalid_cover, "Cover must be between 1400x1400 and 3000x3000 pixels (got #{w})."}}

      {:ok, info} ->
        {:ok, info}

      {:error, _} ->
        {:error, {:invalid_cover, "Cover must be a readable PNG or JPEG file."}}
    end
  end

  ## Readiness

  @doc """
  Check a feed against Apple Podcasts' requirements. Returns `:ok` or `{:error, messages}`.

  Checks: publishable, S3 configured, ASCII slug, title, description, author, language code,
  category name, owner email, channel cover uploaded.
  """
  @spec validate_feed_ready(scope) :: :ok | {:error, [String.t()]}
  def validate_feed_ready(scope) do
    settings = Settings.get()
    c = channel_fields(scope, settings)

    errors =
      [
        if(match?(%Show{publishable: false}, scope), do: "This show is private and has no feed."),
        if(not Settings.s3_configured?(settings), do: "Storage (S3) is not fully configured."),
        if(
          match?(%Show{}, scope) and
            not Regex.match?(~r/\A[A-Za-z0-9][A-Za-z0-9_-]*\z/, scope.slug || ""),
          do: "Show slug must use only letters, numbers, - and _."
        ),
        if(blank?(c.title), do: "Title is required."),
        if(blank?(c.description), do: "Description is required."),
        if(blank?(c.author), do: "Author is required."),
        if(not Regex.match?(~r/\A[a-z]{2,3}(-[A-Za-z0-9]{2,8})*\z/, c.language || ""),
          do: "Language must be a code like \"en\" or \"en-US\"."
        ),
        case Categories.validate(c.category) do
          :ok -> nil
          {:error, msg} -> msg
        end,
        cond do
          blank?(c.owner_email) ->
            "Owner email is required."

          not String.match?(c.owner_email, ~r/\A[^@\s]+@[^@\s]+\.[^@\s]+\z/) ->
            "Owner email is not a valid address."

          true ->
            nil
        end,
        if(is_nil(CoverStore.get(scope_id(scope))),
          do: "Upload channel artwork (square, 1400 to 3000 px, PNG or JPEG)."
        )
      ]
      |> Enum.reject(&is_nil/1)

    if errors == [], do: :ok, else: {:error, errors}
  end

  ## Internals: lookups

  defp fetch_episode(id) do
    case Repo.get(Episode, id) do
      nil -> {:error, :episode_not_found}
      episode -> {:ok, Repo.preload(episode, :show)}
    end
  end

  defp fetch_version(episode, version_id) do
    case Repo.get(Version, version_id) do
      nil -> {:error, :version_not_found}
      %Version{episode_id: eid} = v when eid == episode.id -> {:ok, v}
      _ -> {:error, :version_not_in_episode}
    end
  end

  defp scope_for(%Episode{one_off: true}, _), do: {:ok, :one_offs}
  defp scope_for(%Episode{show: nil}, _), do: {:ok, :one_offs}
  defp scope_for(%Episode{show: %Show{publishable: true} = show}, _), do: {:ok, show}
  defp scope_for(%Episode{show: %Show{} = show}, false), do: {:ok, show}
  defp scope_for(%Episode{}, true), do: {:error, :private_show}

  defp check_publishable(%Show{publishable: false}), do: {:error, :private_show}
  defp check_publishable(_), do: :ok

  defp check_s3(settings),
    do: if(Settings.s3_configured?(settings), do: :ok, else: {:error, :s3_not_configured})

  ## Internals: files

  defp prepare_files(episode, version) do
    with {:ok, mp3} <- resolve_file(version.mp3_file),
         {:ok, %{size: size}} <- stat(mp3),
         :ok <- check_size(version.size_bytes, size),
         {:ok, audio_digest} <- digest(mp3, 8) do
      cover = if version.cover_file in [nil, ""], do: nil, else: resolve_file(version.cover_file)

      base = "episodes/ep#{episode.id}"

      cover_part =
        case cover do
          {:ok, path} ->
            {:ok, d} = digest(path, 12)

            fmt =
              case Image.info(path) do
                {:ok, %{format: f}} -> f
                _ -> :jpeg
              end

            %{
              cover_path: path,
              cover_key: "#{base}/cover-#{d}.#{ext(fmt)}",
              cover_type: content_type(fmt)
            }

          _ ->
            %{cover_path: nil, cover_key: nil, cover_type: nil}
        end

      {:ok,
       Map.merge(cover_part, %{
         mp3_path: mp3,
         size: size,
         audio_key: "#{base}/v#{version.number}-#{audio_digest}.mp3"
       })}
    end
  end

  defp check_size(nil, _), do: {:error, :version_size_missing}
  defp check_size(same, same), do: :ok
  defp check_size(recorded, actual), do: {:error, {:size_mismatch, recorded, actual}}

  defp stat(path) do
    case File.stat(path) do
      {:ok, s} -> {:ok, s}
      {:error, _} -> {:error, {:missing_file, path}}
    end
  end

  # Version file names may be absolute or relative to DATA_DIR, versions/ or covers/.
  defp resolve_file(nil), do: {:error, {:missing_file, nil}}

  defp resolve_file(file) do
    candidates =
      if Path.type(file) == :absolute do
        [file]
      else
        [
          Path.join(Paths.data_dir(), file),
          Path.join(Paths.dir("versions"), file),
          Path.join(Paths.dir("covers"), file)
        ]
      end

    case Enum.find(candidates, &File.regular?/1) do
      nil -> {:error, {:missing_file, file}}
      path -> {:ok, path}
    end
  end

  defp digest(path, hex_chars) do
    hash =
      path
      |> File.stream!(64 * 1024)
      |> Enum.reduce(:crypto.hash_init(:sha256), &:crypto.hash_update(&2, &1))
      |> :crypto.hash_final()
      |> Base.encode16(case: :lower)

    {:ok, binary_part(hash, 0, hex_chars)}
  rescue
    File.Error -> {:error, {:missing_file, path}}
  end

  defp upload_files(store, settings, files) do
    with :ok <- store.put(settings, files.audio_key, {:file, files.mp3_path}, "audio/mpeg") do
      if files.cover_key,
        do: store.put(settings, files.cover_key, {:file, files.cover_path}, files.cover_type),
        else: :ok
    end
  end

  defp upload_feed(store, settings, scope, items) do
    xml = Feed.build(channel(scope, settings), items)
    store.put(settings, feed_key(scope), {:binary, xml}, "application/rss+xml; charset=utf-8")
  end

  defp delete_keys(store, settings, keys) do
    for key <- keys, key not in [nil, ""] do
      case store.delete(settings, key) do
        :ok -> :ok
        err -> Logger.warning("Could not delete object #{key}: #{inspect(err)}")
      end
    end

    :ok
  end

  defp keys(nil), do: []
  defp keys(%Publication{audio_key: a, cover_key: c}), do: Enum.reject([a, c], &is_nil/1)

  defp upsert(nil, attrs),
    do: %Publication{} |> Publication.changeset(attrs) |> Repo.insert()

  defp upsert(%Publication{} = pub, attrs),
    do: pub |> Publication.changeset(attrs) |> Repo.update()

  ## Internals: feed content

  defp feed_key(:one_offs), do: "feeds/one-offs.xml"
  defp feed_key(%Show{slug: slug}), do: "feeds/#{slug}.xml"

  defp scope_id(:one_offs), do: "one_offs"
  defp scope_id(%Show{id: id}), do: "show:#{id}"

  defp scope_slug(:one_offs), do: "one-offs"
  defp scope_slug(%Show{slug: slug}), do: slug

  defp channel_fields(%Show{} = s, _settings) do
    %{
      title: s.name,
      description: s.description,
      author: s.author,
      owner_email: s.owner_email,
      category: s.category,
      language: s.language,
      explicit: s.explicit
    }
  end

  defp channel_fields(:one_offs, st) do
    %{
      title: st.oneoffs_title,
      description: st.oneoffs_description,
      author: st.oneoffs_author,
      owner_email: st.oneoffs_owner_email,
      category: st.oneoffs_category,
      language: st.oneoffs_language,
      explicit: st.oneoffs_explicit
    }
  end

  defp channel(scope, settings) do
    store = ObjectStorage.impl()
    f = channel_fields(scope, settings)

    image =
      case CoverStore.get(scope_id(scope)) do
        nil -> nil
        key -> store.public_url(settings, key)
      end

    %{
      title: f.title,
      description: f.description,
      link: String.trim_trailing(settings.s3_public_base_url || "", "/"),
      language: if(blank?(f.language), do: "en", else: f.language),
      self_url: store.public_url(settings, feed_key(scope)),
      image_url: image,
      category: f.category,
      explicit: f.explicit == true,
      author: f.author,
      owner_name: f.author,
      owner_email: f.owner_email
    }
  end

  # Items for a feed. `replace` is `{episode_id, publication | nil}`: that episode's entry is
  # swapped for the given (not yet saved) publication, or dropped when nil.
  defp items(settings, scope, replace) do
    store = ObjectStorage.impl()

    rows =
      from(p in Publication,
        join: e in Episode,
        on: e.id == p.episode_id,
        join: v in Version,
        on: v.id == p.version_id,
        where: not is_nil(p.version_id),
        select: {p, e, v}
      )
      |> scope_filter(scope)
      |> Repo.all()

    rows =
      case replace do
        nil ->
          rows

        {eid, new_pub} ->
          kept = Enum.reject(rows, fn {_, e, _} -> e.id == eid end)

          if new_pub do
            [{new_pub, Repo.get!(Episode, eid), Repo.get!(Version, new_pub.version_id)} | kept]
          else
            kept
          end
      end

    rows
    |> Enum.sort_by(fn {p, _, _} -> DateTime.to_unix(p.published_at) end, :desc)
    |> Enum.map(fn {p, e, v} ->
      meta = Promptly.Episodes.Metadata.resolve(e)

      %{
        title: meta.title.value || "Episode #{e.id}",
        description: first_present([e.show_notes, e.summary, meta.title.value]),
        author: meta.author.value,
        # The item-level <author> (an email) is only written when this episode sets its own,
        # so inherited addresses stay in the channel owner tag only.
        author_email: if(meta.author_email.source == :episode, do: meta.author_email.value),
        explicit: meta.explicit.value == true,
        pub_date: p.published_at,
        guid: p.guid,
        enclosure_url: store.public_url(settings, p.audio_key),
        enclosure_length: v.size_bytes,
        enclosure_type: "audio/mpeg",
        duration_ms: v.duration_ms,
        episode_number: e.number,
        image_url: p.cover_key && store.public_url(settings, p.cover_key)
      }
    end)
  end

  defp scope_filter(q, :one_offs),
    do: where(q, [_p, e, _v], e.one_off == true or is_nil(e.show_id))

  defp scope_filter(q, %Show{id: id}),
    do: where(q, [_p, e, _v], e.show_id == ^id and e.one_off == false)

  defp has_items?(scope) do
    Repo.exists?(
      scope_filter(
        from(p in Publication,
          join: e in Episode,
          on: e.id == p.episode_id,
          join: v in Version,
          on: v.id == p.version_id,
          where: not is_nil(p.version_id)
        ),
        scope
      )
    )
  end

  defp first_present(list), do: Enum.find(list, "", &(not blank?(&1)))

  defp blank?(v), do: is_nil(v) or (is_binary(v) and String.trim(v) == "")

  defp ext(:png), do: "png"
  defp ext(_), do: "jpg"
  defp content_type(:png), do: "image/png"
  defp content_type(_), do: "image/jpeg"
end
