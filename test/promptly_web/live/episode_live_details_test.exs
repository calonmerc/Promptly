defmodule PromptlyWeb.EpisodeLiveDetailsTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest
  import PromptlyWeb.EpisodeUIHelpers

  alias Promptly.{Episodes, Settings}

  setup do
    {:ok, _} = Settings.update(%{oneoffs_author: "System Author", oneoffs_cover_style: "slate"})
    :ok
  end

  test "shows the inherited values for a one-off", %{conn: conn} do
    ep = analyzed_episode()
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}")

    assert has_element?(view, "#episode-details-form")
    assert has_element?(view, "#hint-author", "System Author")
    assert has_element?(view, "#hint-author", "system defaults")
    assert has_element?(view, "#effective-author", "System Author")
    assert has_element?(view, "#email-warning")
  end

  test "an episode in a show inherits from the show", %{conn: conn} do
    show = show!("Backyard")
    {:ok, _} = Promptly.Shows.update_show(show, %{author: "Show Author"})
    ep = analyzed_episode(%{show_id: show.id})

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}")

    assert has_element?(view, "#hint-author", "Show Author")
    assert has_element?(view, "#hint-author", "Backyard")
    assert has_element?(view, "#effective-author", "Show Author")
  end

  test "saving overrides persists and changes what will be used", %{conn: conn} do
    ep = analyzed_episode()
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}")

    view
    |> form("#episode-details-form",
      episode: %{
        title: "A New Title",
        author: "Guest Host",
        author_email: "guest@example.test",
        explicit: "true",
        cover_style: "ember"
      }
    )
    |> render_submit()

    assert has_element?(view, "#effective-author", "Guest Host")
    assert has_element?(view, "#effective-author", "set on this episode")
    assert has_element?(view, "#effective-explicit", "yes")
    assert has_element?(view, "#effective-cover_style", "ember")

    saved = Episodes.get_episode!(ep.id)
    assert saved.title == "A New Title"
    assert saved.author == "Guest Host"
    assert saved.author_email == "guest@example.test"
    assert saved.explicit == true
    assert saved.cover_style == "ember"
  end

  test "clearing a field goes back to inheriting", %{conn: conn} do
    ep = analyzed_episode()
    {:ok, _} = Episodes.update_episode(ep, %{author: "Guest Host", explicit: false})

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}")
    assert has_element?(view, "#effective-author", "Guest Host")

    view
    |> form("#episode-details-form", episode: %{author: "", explicit: ""})
    |> render_submit()

    assert has_element?(view, "#effective-author", "System Author")
    assert has_element?(view, "#effective-author", "system defaults")

    saved = Episodes.get_episode!(ep.id)
    assert saved.author == nil
    assert saved.explicit == nil
  end

  test "the episode list title links here and an unknown id redirects", %{conn: conn} do
    ep = analyzed_episode()
    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#episode-#{ep.id}-title-link[href='/episodes/#{ep.id}']")

    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/episodes/999999")
  end
end
