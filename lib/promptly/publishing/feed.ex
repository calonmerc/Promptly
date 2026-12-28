defmodule Promptly.Publishing.Feed do
  @moduledoc """
  Builds an RSS 2.0 podcast feed with the iTunes namespace and an `atom:link rel="self"`.

  `build(channel, items)` takes plain maps (no database access):

  Channel keys: `:title`, `:description`, `:link`, `:language`, `:self_url`, `:category`
  (an Apple category name; a sub-category is nested under its parent), `:explicit` (boolean),
  `:author`, `:owner_email`, optional `:image_url`, optional `:owner_name` (defaults to author).

  Item keys: `:title`, `:description`, `:pub_date` (`DateTime`), `:guid`, `:enclosure_url`,
  `:enclosure_length` (bytes), optional `:duration_ms`, `:episode_number`, `:image_url`,
  `:enclosure_type` (default `audio/mpeg`), `:author` (written as `itunes:author`), `:author_email`
  (written as the RSS `<author>`, only when given), `:explicit` (boolean; written as `itunes:explicit`).

  All text is XML-escaped. Characters that are illegal in XML 1.0 are dropped. Non-ASCII text is
  written as UTF-8.
  """

  alias Promptly.Publishing.Categories

  @spec build(map(), [map()]) :: String.t()
  def build(channel, items) do
    IO.iodata_to_binary([
      ~s(<?xml version="1.0" encoding="UTF-8"?>\n),
      ~s(<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd" ),
      ~s(xmlns:content="http://purl.org/rss/1.0/modules/content/" ),
      ~s(xmlns:atom="http://www.w3.org/2005/Atom">\n),
      "<channel>\n",
      channel_xml(channel),
      Enum.map(items, &item_xml/1),
      "</channel>\n</rss>\n"
    ])
  end

  @doc "RFC 822/2822 date, always in GMT: `Wed, 06 Jul 2014 13:00:00 +0000`."
  def rfc822(%DateTime{} = dt) do
    dt = DateTime.shift_zone!(dt, "Etc/UTC")
    day = ~w(Mon Tue Wed Thu Fri Sat Sun) |> Enum.at(Date.day_of_week(dt) - 1)

    month =
      ~w(Jan Feb Mar Apr May Jun Jul Aug Sep Oct Nov Dec) |> Enum.at(dt.month - 1)

    "#{day}, #{pad(dt.day)} #{month} #{dt.year} #{pad(dt.hour)}:#{pad(dt.minute)}:#{pad(dt.second)} +0000"
  end

  @doc "`H:MM:SS`-style duration (`HH:MM:SS`) from milliseconds."
  def duration(ms) when is_integer(ms) and ms >= 0 do
    total = div(ms + 500, 1000)
    "#{pad(div(total, 3600))}:#{pad(div(rem(total, 3600), 60))}:#{pad(rem(total, 60))}"
  end

  @doc "Escape text for XML element content or an attribute value."
  def escape(nil), do: ""

  def escape(text) do
    text
    |> to_string()
    |> strip_invalid()
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
    |> String.replace("\"", "&quot;")
    |> String.replace("'", "&apos;")
  end

  ## Channel

  defp channel_xml(c) do
    owner_name = c[:owner_name] || c[:author]

    [
      tag("title", c.title),
      tag("link", c[:link]),
      tag("description", c.description),
      tag("language", c[:language]),
      ~s(<atom:link href="#{escape(c.self_url)}" rel="self" type="application/rss+xml"/>\n),
      if(c[:image_url], do: ~s(<itunes:image href="#{escape(c.image_url)}"/>\n), else: []),
      category_xml(c[:category]),
      tag("itunes:explicit", if(c[:explicit], do: "true", else: "false")),
      tag("itunes:author", c[:author]),
      owner_xml(owner_name, c[:owner_email])
    ]
  end

  defp category_xml(nil), do: []
  defp category_xml(""), do: []

  defp category_xml(name) do
    case Categories.path(name) do
      {:ok, [top]} ->
        ~s(<itunes:category text="#{escape(top)}"/>\n)

      {:ok, [top, sub]} ->
        ~s(<itunes:category text="#{escape(top)}">\n  <itunes:category text="#{escape(sub)}"/>\n</itunes:category>\n)

      :error ->
        ~s(<itunes:category text="#{escape(name)}"/>\n)
    end
  end

  defp owner_xml(_name, email) when email in [nil, ""], do: []

  defp owner_xml(name, email) do
    [
      "<itunes:owner>\n",
      if(name in [nil, ""], do: [], else: tag("itunes:name", name, "  ")),
      tag("itunes:email", email, "  "),
      "</itunes:owner>\n"
    ]
  end

  ## Items

  defp item_xml(i) do
    [
      "<item>\n",
      tag("title", i.title, "  "),
      tag("description", i[:description] || "", "  "),
      tag("pubDate", rfc822(i.pub_date), "  "),
      ~s(  <guid isPermaLink="false">#{escape(i.guid)}</guid>\n),
      ~s(  <enclosure url="#{escape(i.enclosure_url)}" length="#{i.enclosure_length}" ) <>
        ~s(type="#{escape(i[:enclosure_type] || "audio/mpeg")}"/>\n),
      if(i[:author_email],
        do: tag("author", author_line(i[:author_email], i[:author]), "  "),
        else: []
      ),
      tag("itunes:author", i[:author], "  "),
      if(Map.has_key?(i, :explicit),
        do: tag("itunes:explicit", if(i.explicit, do: "true", else: "false"), "  "),
        else: []
      ),
      if(i[:duration_ms], do: tag("itunes:duration", duration(i.duration_ms), "  "), else: []),
      if(i[:episode_number],
        do: tag("itunes:episode", Integer.to_string(i.episode_number), "  "),
        else: []
      ),
      if(i[:image_url], do: ~s(  <itunes:image href="#{escape(i.image_url)}"/>\n), else: []),
      "</item>\n"
    ]
  end

  # RSS 2.0 <author> is "email (Name)".
  defp author_line(email, nil), do: email
  defp author_line(email, ""), do: email
  defp author_line(email, name), do: "#{email} (#{name})"

  defp tag(_name, nil, _indent), do: []
  defp tag(name, value, indent), do: [indent, "<", name, ">", escape(value), "</", name, ">\n"]
  defp tag(name, value), do: tag(name, value, "")

  defp pad(n), do: n |> Integer.to_string() |> String.pad_leading(2, "0")

  # XML 1.0 Char: #x9 | #xA | #xD | [#x20-#xD7FF] | [#xE000-#xFFFD] | [#x10000-#x10FFFF]
  defp strip_invalid(text) do
    if String.valid?(text) do
      for <<c::utf8 <- text>>, valid_char?(c), into: "", do: <<c::utf8>>
    else
      text |> String.replace_invalid() |> strip_invalid()
    end
  end

  defp valid_char?(c) when c in [0x9, 0xA, 0xD], do: true
  defp valid_char?(c) when c in 0x20..0xD7FF, do: true
  defp valid_char?(c) when c in 0xE000..0xFFFD, do: true
  defp valid_char?(c) when c in 0x10000..0x10FFFF, do: true
  defp valid_char?(_), do: false
end
