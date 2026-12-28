defmodule Promptly.Episodes.MetadataTest do
  use Promptly.DataCase

  alias Promptly.{Episodes, Settings, Shows}
  alias Promptly.Episodes.Metadata

  setup do
    {:ok, _} =
      Settings.update(%{
        oneoffs_title: "One-offs",
        oneoffs_author: "System Author",
        oneoffs_owner_email: "system@example.test",
        oneoffs_explicit: true,
        oneoffs_cover_style: "slate"
      })

    :ok
  end

  defp episode(show_id, attrs \\ %{}) do
    {:ok, ep} = Episodes.create_episode(%{script: "A: hi", show_id: show_id})
    {:ok, ep} = Episodes.update_episode(ep, Map.merge(%{title: "My Episode"}, attrs))
    ep
  end

  test "a one-off inherits from the system defaults" do
    m = Metadata.resolve(episode(nil))

    assert %{value: "System Author", source: :system} = m.author
    assert %{value: "system@example.test", source: :system} = m.author_email
    assert %{value: true, source: :system} = m.explicit
    assert %{value: "slate", source: :system} = m.cover_style
    assert %{value: "My Episode", source: :episode} = m.title
  end

  test "an episode in a show inherits from the show first" do
    {:ok, show} =
      Shows.create_show(%{
        name: "Backyard",
        author: "Show Author",
        owner_email: "show@example.test",
        explicit: false,
        cover_style: "forest"
      })

    m = Metadata.resolve(episode(show.id))

    assert %{value: "Show Author", source: :show} = m.author
    assert %{value: "show@example.test", source: :show} = m.author_email
    assert %{value: false, source: :show} = m.explicit
    assert %{value: "forest", source: :show} = m.cover_style
  end

  test "values the show leaves blank fall through to the system defaults" do
    {:ok, show} = Shows.create_show(%{name: "Backyard", author: "Show Author"})

    m = Metadata.resolve(episode(show.id))

    assert %{value: "Show Author", source: :show} = m.author
    assert %{value: "system@example.test", source: :system} = m.author_email
    assert %{value: "slate", source: :system} = m.cover_style
  end

  test "values set on the episode win over everything" do
    {:ok, show} = Shows.create_show(%{name: "Backyard", author: "Show Author", explicit: true})

    m =
      Metadata.resolve(
        episode(show.id, %{
          author: "Guest",
          author_email: "guest@example.test",
          explicit: false,
          cover_style: "ember"
        })
      )

    assert %{value: "Guest", source: :episode} = m.author
    assert %{value: "guest@example.test", source: :episode} = m.author_email
    # false is a real value, not "unset"
    assert %{value: false, source: :episode} = m.explicit
    assert %{value: "ember", source: :episode} = m.cover_style
  end

  test "blank and whitespace-only values count as unset" do
    m = Metadata.resolve(episode(nil, %{author: "   ", title: ""}))

    assert m.author.source == :system
    # a blank title falls back to the show name or, for a one-off, the feed title
    assert %{value: "One-offs", source: :system} = m.title
  end

  test "a blank title on a show episode falls back to the show's name" do
    {:ok, show} = Shows.create_show(%{name: "Backyard"})

    assert %{value: "Backyard", source: :show} =
             Metadata.resolve(episode(show.id, %{title: nil})).title
  end

  test "values/1 is just the values" do
    assert %{author: "System Author", explicit: true} = Metadata.values(episode(nil))
  end
end
