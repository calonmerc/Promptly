defmodule PromptlyWeb.EpisodesLiveTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest
  import PromptlyWeb.EpisodeUIHelpers

  alias Promptly.Episodes

  test "empty state and New episode button", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#episodes-empty")
    assert has_element?(view, "#new-episode[href='/episodes/new']")
    assert has_element?(view, "#nav-episodes[aria-current=page]")
  end

  test "lists episodes grouped by show with number, badge and next step", %{conn: conn} do
    show = show!()
    a = analyzed_episode(%{show_id: show.id})
    b = analyzed_episode()
    {:ok, _} = Episodes.update_episode(b, %{status: "reviewed"})

    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#group-#{show.id} #episode-#{a.id}")
    assert has_element?(view, "#group-one-off #episode-#{b.id}")
    assert render(element(view, "#episode-#{a.id}-number")) =~ "1"
    assert has_element?(view, "#episode-#{a.id} [data-status=analyzed]")
    assert has_element?(view, "#episode-#{a.id}-title-link[href='/episodes/#{a.id}/cast']")
    assert has_element?(view, "#episode-#{a.id}-next[href='/episodes/#{a.id}/cast']")
    assert has_element?(view, "#episode-#{b.id}-next[href='/episodes/#{b.id}/render']")
  end

  test "next step follows status", %{conn: conn} do
    ep = analyzed_episode()

    for {status, path} <- [
          {"cast", "review"},
          {"rendered", "publish"}
        ] do
      {:ok, _} = Episodes.update_episode(ep, %{status: status})
      {:ok, view, _} = live(conn, ~p"/")
      assert has_element?(view, "#episode-#{ep.id}-next[href='/episodes/#{ep.id}/#{path}']")
    end
  end

  test "filters by show and one-offs", %{conn: conn} do
    show = show!()
    a = analyzed_episode(%{show_id: show.id})
    b = analyzed_episode()

    {:ok, view, _} = live(conn, ~p"/")
    view |> form("#filter-form", %{filter: "one-off"}) |> render_change()
    assert_patched(view, ~p"/?show=one-off")
    assert has_element?(view, "#episode-#{b.id}")
    refute has_element?(view, "#episode-#{a.id}")

    view |> form("#filter-form", %{filter: to_string(show.id)}) |> render_change()
    assert has_element?(view, "#episode-#{a.id}")
    refute has_element?(view, "#episode-#{b.id}")
  end

  test "deletes an episode", %{conn: conn} do
    ep = analyzed_episode()
    {:ok, view, _} = live(conn, ~p"/")
    assert has_element?(view, "#episode-#{ep.id}-delete[data-confirm]")
    view |> element("#episode-#{ep.id}-delete") |> render_click()
    refute has_element?(view, "#episode-#{ep.id}")
    assert Episodes.get_episode(ep.id) == nil
  end
end
