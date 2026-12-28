defmodule Promptly.Publishing.Categories do
  @moduledoc """
  Apple Podcasts categories (https://podcasters.apple.com/support/1691-apple-podcasts-categories).

  Names are the exact `<itunes:category text="...">` values, unescaped (`&` is escaped when the
  feed is built). Casing matters to Apple.
  """

  @tree [
    {"Arts", ["Books", "Design", "Fashion & Beauty", "Food", "Performing Arts", "Visual Arts"]},
    {"Business",
     ["Careers", "Entrepreneurship", "Investing", "Management", "Marketing", "Non-Profit"]},
    {"Comedy", ["Comedy Interviews", "Improv", "Stand-Up"]},
    {"Education", ["Courses", "How To", "Language Learning", "Self-Improvement"]},
    {"Fiction", ["Comedy Fiction", "Drama", "Science Fiction"]},
    {"Government", []},
    {"History", []},
    {"Health & Fitness",
     ["Alternative Health", "Fitness", "Medicine", "Mental Health", "Nutrition", "Sexuality"]},
    {"Kids & Family", ["Education for Kids", "Parenting", "Pets & Animals", "Stories for Kids"]},
    {"Leisure",
     [
       "Animation & Manga",
       "Automotive",
       "Aviation",
       "Crafts",
       "Games",
       "Hobbies",
       "Home & Garden",
       "Video Games"
     ]},
    {"Music", ["Music Commentary", "Music History", "Music Interviews"]},
    {"News",
     [
       "Business News",
       "Daily News",
       "Entertainment News",
       "News Commentary",
       "Politics",
       "Sports News",
       "Tech News"
     ]},
    {"Religion & Spirituality",
     ["Buddhism", "Christianity", "Hinduism", "Islam", "Judaism", "Religion", "Spirituality"]},
    {"Science",
     [
       "Astronomy",
       "Chemistry",
       "Earth Sciences",
       "Life Sciences",
       "Mathematics",
       "Natural Sciences",
       "Nature",
       "Physics",
       "Social Sciences"
     ]},
    {"Society & Culture",
     ["Documentary", "Personal Journals", "Philosophy", "Places & Travel", "Relationships"]},
    {"Sports",
     [
       "Baseball",
       "Basketball",
       "Cricket",
       "Fantasy Sports",
       "Football",
       "Golf",
       "Hockey",
       "Rugby",
       "Running",
       "Soccer",
       "Swimming",
       "Tennis",
       "Volleyball",
       "Wilderness",
       "Wrestling"
     ]},
    {"Technology", []},
    {"True Crime", []},
    {"TV & Film",
     ["After Shows", "Film History", "Film Interviews", "Film Reviews", "TV Reviews"]}
  ]

  @doc "Every valid category value, top level and sub-categories."
  @spec list() :: [String.t()]
  def list, do: Enum.flat_map(@tree, fn {top, subs} -> [top | subs] end)

  @doc "Top-level categories only."
  def top_level, do: Enum.map(@tree, &elem(&1, 0))

  @doc "The category tree as `[{top, [sub]}]`."
  def tree, do: @tree

  @spec valid?(term()) :: boolean()
  def valid?(name) when is_binary(name), do: name in list()
  def valid?(_), do: false

  @doc """
  `{:ok, [top]}` for a top-level category, `{:ok, [top, sub]}` for a sub-category,
  `:error` otherwise.
  """
  def path(name) when is_binary(name) do
    Enum.find_value(@tree, :error, fn {top, subs} ->
      cond do
        name == top -> {:ok, [top]}
        name in subs -> {:ok, [top, name]}
        true -> nil
      end
    end)
  end

  def path(_), do: :error

  @doc "Check a category value. Returns `:ok` or `{:error, message}`."
  def validate(name) do
    cond do
      name in [nil, ""] ->
        {:error, "Category is not set."}

      valid?(name) ->
        :ok

      true ->
        {:error, "\"#{name}\" is not an Apple Podcasts category (names are case-sensitive)."}
    end
  end
end
