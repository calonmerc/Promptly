defmodule PromptlyWeb.PronunciationsLiveTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Promptly.Shows

  test "renders hint and nav", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/pronunciations")
    assert has_element?(view, "#nav-pronunciations[aria-current=page]")
    assert has_element?(view, "#pronunciation-hint")
    assert html =~ "only in the text sent to TTS"
    assert html =~ "whole-word and case-insensitive"
    assert html =~ "show page"
    assert has_element?(view, "#shared-pron-list li", "No entries yet.")
  end

  test "lists existing shared entries but not show entries", %{conn: conn} do
    {:ok, show} = Shows.create_show(%{name: "S"})
    {:ok, _} = Shows.create_pronunciation(%{term: "GPU", spoken: "gee pee you"})
    {:ok, _} = Shows.create_pronunciation(%{term: "NASA", spoken: "nassa", show_id: show.id})

    {:ok, _view, html} = live(conn, ~p"/pronunciations")
    assert html =~ "GPU"
    assert html =~ "gee pee you"
    refute html =~ "NASA"
  end

  test "add, edit and delete an entry", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/pronunciations")

    view
    |> form("#shared-pron-form", pronunciation: %{term: "SQL", spoken: "sequel"})
    |> render_submit()

    [p] = Shows.list_pronunciations(nil)
    assert {p.term, p.spoken, p.show_id} == {"SQL", "sequel", nil}
    assert has_element?(view, "#shared-pron-list", "sequel")

    view |> element("#edit-pron-#{p.id}") |> render_click()
    assert has_element?(view, "#shared-pron-cancel")
    assert has_element?(view, "#shared-pron-form input[value=SQL]")

    view
    |> form("#shared-pron-form", pronunciation: %{spoken: "ess queue ell"})
    |> render_submit()

    assert Shows.get_pronunciation!(p.id).spoken == "ess queue ell"
    refute has_element?(view, "#shared-pron-cancel")
    assert length(Shows.list_pronunciations(nil)) == 1

    view |> element("#delete-pron-#{p.id}") |> render_click()
    assert Shows.list_pronunciations(nil) == []
    assert has_element?(view, "#shared-pron-list li", "No entries yet.")
  end

  test "shows validation errors for duplicates and blanks", %{conn: conn} do
    {:ok, _} = Shows.create_pronunciation(%{term: "GPU", spoken: "gee pee you"})
    {:ok, view, _} = live(conn, ~p"/pronunciations")

    html =
      view
      |> form("#shared-pron-form", pronunciation: %{term: "gpu", spoken: "x"})
      |> render_submit()

    assert html =~ "already exists in this list"
    assert length(Shows.list_pronunciations(nil)) == 1

    html =
      view |> form("#shared-pron-form", pronunciation: %{term: "", spoken: ""}) |> render_submit()

    assert html =~ "can&#39;t be blank"
  end
end
