Code.require_file("publishing/xml_helper.exs", __DIR__)

defmodule Promptly.Publishing.FakeStorage do
  @moduledoc false
  @behaviour Promptly.Storage.ObjectStorage
  alias Promptly.Storage.S3

  def start,
    do: Agent.start_link(fn -> %{objects: %{}, fail_put: nil, deleted: []} end, name: __MODULE__)

  def objects, do: Agent.get(__MODULE__, & &1.objects)
  def deleted, do: Agent.get(__MODULE__, & &1.deleted)
  def fail_put(key), do: Agent.update(__MODULE__, &%{&1 | fail_put: key})

  def get(key), do: Map.fetch!(objects(), key)

  @impl true
  def put(settings, key, body, type) do
    if Agent.get(__MODULE__, & &1.fail_put) == key do
      {:error, :boom}
    else
      data =
        case body do
          {:binary, b} -> b
          {:file, p} -> File.read!(p)
        end

      Agent.update(__MODULE__, &put_in(&1.objects[S3.full_key(settings, key)], {data, type}))
    end
  end

  @impl true
  def delete(settings, key) do
    Agent.update(__MODULE__, fn st ->
      k = S3.full_key(settings, key)
      %{st | objects: Map.delete(st.objects, k), deleted: [k | st.deleted]}
    end)
  end

  @impl true
  def head(_settings, _key), do: {:error, :not_found}

  @impl true
  defdelegate public_url(settings, key), to: S3
end

defmodule Promptly.PublishingTest do
  use Promptly.DataCase, async: false

  import Mox
  import Promptly.Publishing.XmlHelper

  alias Promptly.Episodes.Episode
  alias Promptly.Publishing
  alias Promptly.Publishing.{CoverStore, Publication}
  alias Promptly.Rendering.Version
  alias Promptly.Settings
  alias Promptly.Shows.Show
  alias Promptly.Publishing.FakeStorage, as: Fake
  alias Promptly.Storage.ObjectStorageMock, as: Mock

  setup :verify_on_exit!

  setup do
    start_supervised!(%{id: :fake_storage, start: {Fake, :start, []}})
    stub_with(Mock, Fake)

    dir =
      Path.join(
        Promptly.Paths.data_dir(),
        "publishing_test_#{System.unique_integer([:positive])}"
      )

    File.mkdir_p!(dir)

    on_exit(fn ->
      File.rm_rf!(dir)
      File.rm(Path.join(Promptly.Paths.data_dir(), "feed_covers.json"))
    end)

    File.rm(Path.join(Promptly.Paths.data_dir(), "feed_covers.json"))

    {:ok, _} =
      Settings.update(%{
        s3_endpoint: "https://s3.example.test",
        s3_bucket: "pods",
        s3_access_key: "AK",
        s3_secret_key: "SK",
        s3_public_base_url: "https://cdn.example.test/pods",
        s3_prefix: "promptly",
        oneoffs_title: "One-offs & more",
        oneoffs_author: "Kyle",
        oneoffs_owner_email: "kyle@example.test",
        oneoffs_category: "Technology"
      })

    {:ok, dir: dir}
  end

  ## Fixtures

  defp show!(attrs \\ %{}) do
    Repo.insert!(
      struct!(
        Show,
        Map.merge(
          %{
            name: "Backyard Astronomy",
            slug: "backyard",
            description: "Stars & more",
            author: "Mara",
            owner_email: "mara@example.test",
            category: "Astronomy",
            language: "en",
            publishable: true
          },
          attrs
        )
      )
    )
  end

  defp episode!(attrs) do
    Repo.insert!(
      struct!(
        Episode,
        Map.merge(%{title: "Binoculars & you", show_notes: "Notes <1>", number: 1}, attrs)
      )
    )
  end

  defp version!(dir, episode, number, content, opts \\ []) do
    mp3 = Path.join(dir, "ep#{episode.id}-v#{number}.mp3")
    File.write!(mp3, content)

    cover =
      case Keyword.get(opts, :cover) do
        nil ->
          nil

        data ->
          path = Path.join(dir, "ep#{episode.id}-v#{number}.jpg")
          File.write!(path, data)
          path
      end

    Repo.insert!(%Version{
      episode_id: episode.id,
      number: number,
      mp3_file: mp3,
      cover_file: cover,
      duration_ms: 125_000,
      size_bytes: byte_size(content)
    })
  end

  defp feed(key), do: key |> Fake.get() |> elem(0)

  defp feed_doc(key), do: key |> feed() |> parse()

  defp jpeg(size), do: <<0xFF, 0xD8, 0xFF, 0xC0, 17::16, 8, size::16, size::16, 3, 0::96>>

  ## Tests

  test "publish uploads audio, cover and feed, and records the publication", %{dir: dir} do
    show = show!()
    ep = episode!(%{show_id: show.id})
    v = version!(dir, ep, 1, "MP3-ONE", cover: "COVER-A")

    assert :unpublished = Publishing.status(ep)
    assert {:ok, %Publication{} = pub} = Publishing.publish(ep.id, v.id)
    assert {:published, ^pub} = Publishing.status(ep.id)

    assert pub.audio_key =~ ~r|^episodes/ep\d+/v1-[0-9a-f]{8}\.mp3$|
    assert pub.cover_key =~ ~r|^episodes/ep\d+/cover-[0-9a-f]{12}\.jpg$|
    assert {:ok, _} = Ecto.UUID.cast(pub.guid)
    assert pub.version_id == v.id

    assert {"MP3-ONE", "audio/mpeg"} = Fake.get("promptly/" <> pub.audio_key)
    assert {"COVER-A", "image/jpeg"} = Fake.get("promptly/" <> pub.cover_key)
    assert {_xml, "application/rss+xml; charset=utf-8"} = Fake.get("promptly/feeds/backyard.xml")

    doc = feed_doc("promptly/feeds/backyard.xml")
    assert texts(doc, "/rss/channel/title") == ["Backyard Astronomy"]
    assert texts(doc, "/rss/channel/item/title") == ["Binoculars & you"]
    assert texts(doc, "/rss/channel/item/description") == ["Notes <1>"]
    assert texts(doc, "/rss/channel/item/guid") == [pub.guid]
    assert texts(doc, "/rss/channel/item/itunes:duration") == ["00:02:05"]
    assert texts(doc, "/rss/channel/item/itunes:episode") == ["1"]
    assert attr(doc, "/rss/channel/item/enclosure/@length") == [to_string(v.size_bytes)]
    assert attr(doc, "/rss/channel/item/enclosure/@length") == ["7"]
    assert attr(doc, "/rss/channel/item/enclosure/@type") == ["audio/mpeg"]

    assert attr(doc, "/rss/channel/item/enclosure/@url") ==
             ["https://cdn.example.test/pods/promptly/" <> pub.audio_key]

    assert attr(doc, "/rss/channel/atom:link/@href") == [Publishing.feed_url(show)]

    assert Publishing.feed_url(show) ==
             "https://cdn.example.test/pods/promptly/feeds/backyard.xml"

    assert Publishing.feed_url(:one_offs) ==
             "https://cdn.example.test/pods/promptly/feeds/one-offs.xml"
  end

  test "GUID and pubDate stay put, keys change, old objects are deleted, new version only on publish",
       %{dir: dir} do
    show = show!()
    ep = episode!(%{show_id: show.id})
    v1 = version!(dir, ep, 1, "MP3-ONE", cover: "COVER-A")
    {:ok, p1} = Publishing.publish(ep.id, v1.id)

    # Creating a newer version does not change what is published.
    v2 = version!(dir, ep, 2, "MP3-TWO-LONGER", cover: "COVER-B")
    assert {:published, %{version_id: vid}} = Publishing.status(ep)
    assert vid == v1.id

    assert attr(feed_doc("promptly/feeds/backyard.xml"), "/rss/channel/item/enclosure/@length") ==
             ["7"]

    {:ok, p2} = Publishing.publish(ep.id, v2.id)
    assert p2.id == p1.id
    assert p2.guid == p1.guid
    assert p2.published_at == p1.published_at
    assert p2.audio_key != p1.audio_key
    assert p2.cover_key != p1.cover_key
    assert p2.version_id == v2.id

    objects = Fake.objects()
    refute Map.has_key?(objects, "promptly/" <> p1.audio_key)
    refute Map.has_key?(objects, "promptly/" <> p1.cover_key)
    assert Map.has_key?(objects, "promptly/" <> p2.audio_key)
    assert ("promptly/" <> p1.audio_key) in Fake.deleted()

    doc = feed_doc("promptly/feeds/backyard.xml")
    assert length(texts(doc, "/rss/channel/item")) == 1

    assert attr(doc, "/rss/channel/item/enclosure/@length") == [
             to_string(byte_size("MP3-TWO-LONGER"))
           ]

    assert attr(doc, "/rss/channel/item/enclosure/@url") == [
             "https://cdn.example.test/pods/promptly/" <> p2.audio_key
           ]

    assert texts(doc, "/rss/channel/item/guid") == [p1.guid]
  end

  test "republishing the same version keeps its objects", %{dir: dir} do
    ep = episode!(%{show_id: show!().id})
    v = version!(dir, ep, 1, "MP3-ONE", cover: "COVER-A")
    {:ok, p1} = Publishing.publish(ep.id, v.id)
    {:ok, p2} = Publishing.publish(ep.id, v.id)
    assert p1.audio_key == p2.audio_key
    assert Map.has_key?(Fake.objects(), "promptly/" <> p2.audio_key)
    assert Map.has_key?(Fake.objects(), "promptly/" <> p2.cover_key)
  end

  test "unpublish removes the item, rewrites the feed, deletes objects and keeps the GUID", %{
    dir: dir
  } do
    show = show!()
    ep = episode!(%{show_id: show.id})
    other = episode!(%{show_id: show.id, title: "Other", number: 2})
    v = version!(dir, ep, 1, "MP3-ONE", cover: "COVER-A")
    vo = version!(dir, other, 1, "OTHER-MP3")
    {:ok, p1} = Publishing.publish(ep.id, v.id)
    {:ok, po} = Publishing.publish(other.id, vo.id)
    assert length(texts(feed_doc("promptly/feeds/backyard.xml"), "/rss/channel/item")) == 2

    assert {:ok, cleared} = Publishing.unpublish(ep.id)
    assert cleared.version_id == nil and cleared.audio_key == nil and cleared.published_at == nil
    assert cleared.guid == p1.guid
    assert :unpublished = Publishing.status(ep)

    refute Map.has_key?(Fake.objects(), "promptly/" <> p1.audio_key)
    refute Map.has_key?(Fake.objects(), "promptly/" <> p1.cover_key)
    assert Map.has_key?(Fake.objects(), "promptly/" <> po.audio_key)

    doc = feed_doc("promptly/feeds/backyard.xml")
    assert texts(doc, "/rss/channel/item/title") == ["Other"]

    assert {:error, :not_published} = Publishing.unpublish(ep.id)

    {:ok, again} = Publishing.publish(ep.id, v.id)
    assert again.guid == p1.guid
    assert again.id == p1.id
    assert length(texts(feed_doc("promptly/feeds/backyard.xml"), "/rss/channel/item")) == 2

    # Last item removed: feed stays, with no items.
    {:ok, _} = Publishing.unpublish(ep.id)
    {:ok, _} = Publishing.unpublish(other.id)
    assert texts(feed_doc("promptly/feeds/backyard.xml"), "/rss/channel/item") == []
  end

  test "one-offs go to the shared feed built from settings", %{dir: dir} do
    ep = episode!(%{one_off: true, title: "Solo"})
    v = version!(dir, ep, 1, "SOLO")
    assert {:ok, pub} = Publishing.publish(ep.id, v.id)
    assert pub.cover_key == nil

    doc = feed_doc("promptly/feeds/one-offs.xml")
    assert texts(doc, "/rss/channel/title") == ["One-offs & more"]
    assert texts(doc, "/rss/channel/itunes:author") == ["Kyle"]
    assert texts(doc, "/rss/channel/itunes:owner/itunes:email") == ["kyle@example.test"]
    assert attr(doc, "/rss/channel/itunes:category/@text") == ["Technology"]
    assert texts(doc, "/rss/channel/item/title") == ["Solo"]
    refute Map.has_key?(Fake.objects(), "promptly/feeds/backyard.xml")
  end

  test "feeds do not mix shows and one-offs", %{dir: dir} do
    s1 = show!()
    s2 = show!(%{slug: "other", name: "Other Show"})
    e1 = episode!(%{show_id: s1.id, title: "A"})
    e2 = episode!(%{show_id: s2.id, title: "B"})
    e3 = episode!(%{title: "C"})

    for e <- [e1, e2, e3],
        do: {:ok, _} = Publishing.publish(e.id, version!(dir, e, 1, "x#{e.id}").id)

    assert texts(feed_doc("promptly/feeds/backyard.xml"), "/rss/channel/item/title") == ["A"]
    assert texts(feed_doc("promptly/feeds/other.xml"), "/rss/channel/item/title") == ["B"]
    assert texts(feed_doc("promptly/feeds/one-offs.xml"), "/rss/channel/item/title") == ["C"]
  end

  test "private shows are refused and nothing is uploaded", %{dir: dir} do
    show = show!(%{publishable: false})
    ep = episode!(%{show_id: show.id})
    v = version!(dir, ep, 1, "x")
    assert {:error, :private_show} = Publishing.publish(ep.id, v.id)
    assert Fake.objects() == %{}
    assert :unpublished = Publishing.status(ep)
    assert {:error, :private_show} = Publishing.refresh_feed(show)
    assert {:error, :private_show} = Publishing.upload_show_cover(show, "/x")
    assert {:error, [msg | _]} = Publishing.validate_feed_ready(show)
    assert msg =~ "private"
  end

  test "a channel cover is drawn and uploaded when none exists", %{dir: dir} do
    Application.put_env(:promptly, :auto_channel_cover, true)
    on_exit(fn -> Application.put_env(:promptly, :auto_channel_cover, false) end)

    show = show!()
    ep = episode!(%{show_id: show.id})
    v = version!(dir, ep, 1, "abc")

    assert {:ok, _} = Publishing.publish(ep.id, v.id)
    assert Publishing.channel_cover_key(show)
    doc = feed_doc("promptly/feeds/#{show.slug}.xml")
    assert [href] = attr(doc, "/rss/channel/itunes:image/@href")
    assert href =~ "/covers/"
  end

  test "feed items carry the episode's resolved author and explicit flag", %{dir: dir} do
    show = show!(%{author: "Show Author", explicit: true})
    inherited = episode!(%{show_id: show.id, title: "Inherits", number: 1})

    own =
      episode!(%{
        show_id: show.id,
        title: "Own",
        number: 2,
        author: "Guest",
        author_email: "guest@example.test",
        explicit: false
      })

    for ep <- [inherited, own] do
      v = version!(dir, ep, 1, "MP3-#{ep.id}")
      assert {:ok, _} = Publishing.publish(ep.id, v.id)
    end

    doc = feed_doc("promptly/feeds/#{show.slug}.xml")

    assert texts(doc, "/rss/channel/item/itunes:author") |> Enum.sort() == [
             "Guest",
             "Show Author"
           ]

    assert texts(doc, "/rss/channel/item/itunes:explicit") |> Enum.sort() == ["false", "true"]
    # an item <author> is only written for an address set on that episode
    assert texts(doc, "/rss/channel/item/author") == ["guest@example.test (Guest)"]
  end

  test "other refusals", %{dir: dir} do
    show = show!()
    ep = episode!(%{show_id: show.id})
    other = episode!(%{show_id: show.id, title: "o"})
    v = version!(dir, ep, 1, "abc")
    vo = version!(dir, other, 1, "abc")

    assert {:error, :episode_not_found} = Publishing.publish(0, v.id)
    assert {:error, :version_not_found} = Publishing.publish(ep.id, 0)
    assert {:error, :version_not_in_episode} = Publishing.publish(ep.id, vo.id)

    Repo.update!(Ecto.Changeset.change(v, size_bytes: 99))
    assert {:error, {:size_mismatch, 99, 3}} = Publishing.publish(ep.id, v.id)

    Repo.update!(Ecto.Changeset.change(v, size_bytes: nil))
    assert {:error, :version_size_missing} = Publishing.publish(ep.id, v.id)

    File.rm!(vo.mp3_file)
    assert {:error, {:missing_file, _}} = Publishing.publish(other.id, vo.id)

    Repo.update!(Ecto.Changeset.change(Settings.get(), s3_secret_key: nil))
    assert {:error, :s3_not_configured} = Publishing.publish(ep.id, v.id)
    assert Fake.objects() == %{}
  end

  test "a failing feed upload leaves no new objects and no publication", %{dir: dir} do
    show = show!()
    ep = episode!(%{show_id: show.id})
    v = version!(dir, ep, 1, "abc", cover: "C")
    Fake.fail_put("feeds/backyard.xml")

    assert {:error, :boom} = Publishing.publish(ep.id, v.id)
    assert Fake.objects() == %{}
    assert :unpublished = Publishing.status(ep)
    assert Repo.aggregate(Publication, :count) == 0
  end

  test "failed republish keeps the previously published objects", %{dir: dir} do
    show = show!()
    ep = episode!(%{show_id: show.id})
    {:ok, p1} = Publishing.publish(ep.id, version!(dir, ep, 1, "one").id)
    v2 = version!(dir, ep, 2, "two!")
    Fake.fail_put("feeds/backyard.xml")

    assert {:error, :boom} = Publishing.publish(ep.id, v2.id)
    assert Map.has_key?(Fake.objects(), "promptly/" <> p1.audio_key)
    assert {:published, %{audio_key: key}} = Publishing.status(ep)
    assert key == p1.audio_key
    # audio + (previous) feed
    assert map_size(Fake.objects()) == 2
  end

  test "channel covers: validation, digest key, feed image, replacement", %{dir: dir} do
    show = show!()
    path = Path.join(dir, "cover.jpg")
    File.write!(path, jpeg(1500))

    assert {:ok, key} = Publishing.upload_show_cover(show, path)
    assert key =~ ~r|^covers/backyard-[0-9a-f]{12}\.jpg$|
    assert {"" <> _, "image/jpeg"} = Fake.get("promptly/" <> key)
    assert Publishing.channel_cover_key(show) == key
    # No published items yet, so no feed was written.
    refute Map.has_key?(Fake.objects(), "promptly/feeds/backyard.xml")

    ep = episode!(%{show_id: show.id})
    {:ok, _} = Publishing.publish(ep.id, version!(dir, ep, 1, "x").id)

    assert attr(feed_doc("promptly/feeds/backyard.xml"), "/rss/channel/itunes:image/@href") ==
             ["https://cdn.example.test/pods/promptly/" <> key]

    new_path = Path.join(dir, "cover2.jpg")
    File.write!(new_path, jpeg(2000))
    assert {:ok, key2} = Publishing.upload_show_cover(show, new_path)
    assert key2 != key

    assert attr(feed_doc("promptly/feeds/backyard.xml"), "/rss/channel/itunes:image/@href") ==
             ["https://cdn.example.test/pods/promptly/" <> key2]

    refute Map.has_key?(Fake.objects(), "promptly/" <> key)

    bad = Path.join(dir, "small.jpg")
    File.write!(bad, jpeg(500))
    assert {:error, {:invalid_cover, msg}} = Publishing.upload_show_cover(show, bad)
    assert msg =~ "1400"
    File.write!(bad, "not an image")
    assert {:error, {:invalid_cover, _}} = Publishing.upload_show_cover(show, bad)
    assert Publishing.channel_cover_key(show) == key2

    assert {:ok, ok} = Publishing.upload_oneoffs_cover(path)
    assert ok =~ ~r|^covers/one-offs-|
    assert Publishing.channel_cover_key(:one_offs) == ok
    assert CoverStore.get("one_offs") == ok
  end

  test "validate_feed_ready", %{dir: dir} do
    show = show!(%{category: "Astro", language: "english", owner_email: nil, author: nil})
    assert {:error, errors} = Publishing.validate_feed_ready(show)
    text = Enum.join(errors, "\n")
    assert text =~ "Author is required"
    assert text =~ "Language"
    assert text =~ "not an Apple Podcasts category"
    assert text =~ "Owner email is required"
    assert text =~ "artwork"

    good = show!(%{slug: "good"})
    path = Path.join(dir, "c.jpg")
    File.write!(path, jpeg(3000))
    {:ok, _} = Publishing.upload_show_cover(good, path)
    assert :ok = Publishing.validate_feed_ready(good)

    assert {:error, errs} = Publishing.validate_feed_ready(:one_offs)
    assert Enum.any?(errs, &(&1 =~ "artwork"))
    {:ok, _} = Publishing.upload_oneoffs_cover(path)
    assert :ok = Publishing.validate_feed_ready(:one_offs)
  end

  test "owner email warning text" do
    assert Publishing.owner_email_warning() == "The owner email is visible in a public feed."
  end
end
