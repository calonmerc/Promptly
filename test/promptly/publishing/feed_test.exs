Code.require_file("xml_helper.exs", __DIR__)

defmodule Promptly.Publishing.FeedTest do
  use ExUnit.Case, async: true

  alias Promptly.Publishing.{Categories, Feed}

  @channel %{
    title: "Backyard & \"Astronomy\"",
    description: "Stars <b>and</b> it's fun",
    link: "https://cdn.example.test/pods",
    language: "en",
    self_url: "https://cdn.example.test/pods/feeds/backyard.xml",
    image_url: "https://cdn.example.test/pods/covers/backyard-abc.jpg",
    category: "Astronomy",
    explicit: false,
    author: "Mara & Theo",
    owner_email: "me@example.test"
  }

  @item %{
    title: "Binoculars <first>",
    description: "Notes with ümlaut, & ampersand \u0001 and ]]> tricks",
    pub_date: ~U[2026-03-04 05:06:07Z],
    guid: "7d3f0c1e-0000-4000-8000-000000000001",
    enclosure_url: "https://cdn.example.test/pods/episodes/ep1/v1-abcd1234.mp3",
    enclosure_length: 1_234_567,
    duration_ms: 3_725_400,
    episode_number: 4,
    image_url: "https://cdn.example.test/pods/episodes/ep1/cover-x.jpg"
  }

  import Promptly.Publishing.XmlHelper

  test "builds well-formed XML with channel and item tags" do
    xml = Feed.build(@channel, [@item])
    assert String.starts_with?(xml, ~s(<?xml version="1.0" encoding="UTF-8"?>))
    assert xml =~ ~s(xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd")
    doc = parse(xml)

    assert texts(doc, "/rss/channel/title") == ["Backyard & \"Astronomy\""]
    assert texts(doc, "/rss/channel/description") == ["Stars <b>and</b> it's fun"]
    assert texts(doc, "/rss/channel/language") == ["en"]
    assert texts(doc, "/rss/channel/itunes:explicit") == ["false"]
    assert texts(doc, "/rss/channel/itunes:author") == ["Mara & Theo"]
    assert texts(doc, "/rss/channel/itunes:owner/itunes:email") == ["me@example.test"]
    assert texts(doc, "/rss/channel/itunes:owner/itunes:name") == ["Mara & Theo"]
    assert attr(doc, "/rss/channel/itunes:image/@href") == [@channel.image_url]
    assert attr(doc, "/rss/channel/atom:link/@href") == [@channel.self_url]
    assert attr(doc, "/rss/channel/atom:link/@rel") == ["self"]
    # Sub-category nested under its parent
    assert attr(doc, "/rss/channel/itunes:category/@text") == ["Science"]
    assert attr(doc, "/rss/channel/itunes:category/itunes:category/@text") == ["Astronomy"]

    assert texts(doc, "/rss/channel/item/title") == ["Binoculars <first>"]

    assert texts(doc, "/rss/channel/item/description") == [
             "Notes with ümlaut, & ampersand  and ]]> tricks"
           ]

    assert texts(doc, "/rss/channel/item/pubDate") == ["Wed, 04 Mar 2026 05:06:07 +0000"]
    assert texts(doc, "/rss/channel/item/guid") == [@item.guid]
    assert attr(doc, "/rss/channel/item/guid/@isPermaLink") == ["false"]
    assert attr(doc, "/rss/channel/item/enclosure/@url") == [@item.enclosure_url]
    assert attr(doc, "/rss/channel/item/enclosure/@length") == ["1234567"]
    assert attr(doc, "/rss/channel/item/enclosure/@type") == ["audio/mpeg"]
    assert texts(doc, "/rss/channel/item/itunes:duration") == ["01:02:05"]
    assert texts(doc, "/rss/channel/item/itunes:episode") == ["4"]
    assert attr(doc, "/rss/channel/item/itunes:image/@href") == [@item.image_url]
  end

  test "optional tags are left out" do
    channel =
      @channel
      |> Map.drop([:image_url, :owner_email])
      |> Map.put(:category, "Technology")
      |> Map.put(:explicit, true)

    item = Map.drop(@item, [:episode_number, :duration_ms, :image_url])
    doc = parse(Feed.build(channel, [item]))

    assert attr(doc, "/rss/channel/itunes:image/@href") == []
    assert texts(doc, "/rss/channel/itunes:owner") == []
    assert texts(doc, "/rss/channel/itunes:explicit") == ["true"]
    assert attr(doc, "/rss/channel/itunes:category/@text") == ["Technology"]
    assert texts(doc, "/rss/channel/item/itunes:episode") == []
    assert texts(doc, "/rss/channel/item/itunes:duration") == []
  end

  test "empty feed is still well-formed" do
    doc = parse(Feed.build(@channel, []))
    assert texts(doc, "/rss/channel/item") == []
  end

  test "escape and date helpers" do
    assert Feed.escape("a&b<c>\"d\"'e'") == "a&amp;b&lt;c&gt;&quot;d&quot;&apos;e&apos;"
    assert Feed.escape("x\u0000y￾z") == "xyz"
    assert Feed.escape(<<"ok", 0xFF>>) =~ "ok"
    assert Feed.rfc822(~U[2014-07-06 13:00:00Z]) == "Sun, 06 Jul 2014 13:00:00 +0000"
    assert Feed.duration(59_499) == "00:00:59"
    assert Feed.duration(60_000) == "00:01:00"
  end

  test "categories" do
    assert Categories.valid?("Technology")
    assert Categories.valid?("Fashion & Beauty")
    refute Categories.valid?("Kids & family")
    refute Categories.valid?("technology")
    assert Categories.path("Astronomy") == {:ok, ["Science", "Astronomy"]}
    assert Categories.path("True Crime") == {:ok, ["True Crime"]}
    assert :error = Categories.path("Nope")
    assert Categories.validate("History") == :ok
    assert {:error, _} = Categories.validate("Nope")
    assert {:error, _} = Categories.validate(nil)
    assert length(Categories.list()) == length(Enum.uniq(Categories.list()))
    assert length(Categories.top_level()) == 19
  end
end
