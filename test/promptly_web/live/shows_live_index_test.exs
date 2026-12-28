defmodule PromptlyWeb.ShowsLiveIndexTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Promptly.{Episodes, Repo, Shows}
  alias Promptly.Episodes.Episode

  test "empty state and new show button", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/shows")
    assert has_element?(view, "#nav-shows[aria-current=page]")
    assert has_element?(view, "#shows-empty")
    assert has_element?(view, "#new-show[href='/shows/new']")
  end

  test "lists shows with counts, badges and edit links", %{conn: conn} do
    {:ok, a} = Shows.create_show(%{name: "Alpha", publishable: true})
    {:ok, b} = Shows.create_show(%{name: "Beta"})

    for t <- ~w(one two) do
      Repo.insert!(%Episode{title: t, status: "draft", show_id: a.id, source_script: "x"})
    end

    # One-off episodes are not counted
    Repo.insert!(%Episode{title: "solo", status: "draft", one_off: true, source_script: "x"})
    assert length(Episodes.list_episodes()) == 3

    {:ok, view, _} = live(conn, ~p"/shows")
    assert has_element?(view, "#shows-#{a.id}[href='/shows/#{a.id}']", "Alpha")
    assert has_element?(view, "#episode-count-#{a.id}", "2 episodes")
    assert has_element?(view, "#episode-count-#{b.id}", "0 episodes")
    assert has_element?(view, "#publishable-#{a.id}")
    refute has_element?(view, "#publishable-#{b.id}")
    assert has_element?(view, "#private-#{b.id}")
  end

  test "card navigates to the edit page", %{conn: conn} do
    {:ok, a} = Shows.create_show(%{name: "Alpha"})
    {:ok, view, _} = live(conn, ~p"/shows")
    view |> element("#shows-#{a.id}") |> render_click()
    assert_redirect(view, ~p"/shows/#{a.id}")
  end
end
