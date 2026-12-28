defmodule PromptlyWeb.LayoutTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest

  test "nav links, title and footer", %{conn: conn} do
    {:ok, view, html} = live(conn, ~p"/settings")

    for path <- ~w(/ /episodes/new /shows /library /pronunciations /settings) do
      assert has_element?(view, "#main-nav a[href='#{path}']")
    end

    assert html =~ "A podcast about anything, on demand."
    assert html =~ "Promptly"
    assert has_element?(view, "#footer a[href='https://github.com/calonmerc/Promptly']")
    assert has_element?(view, "#flash-group")
  end
end
