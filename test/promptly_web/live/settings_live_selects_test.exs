defmodule PromptlyWeb.SettingsLiveSelectsTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest

  alias Promptly.Settings

  test "one-offs category and cover style are selects", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/settings")

    assert has_element?(
             view,
             "select#setting_oneoffs_category optgroup[label=Arts] option[value=Books]"
           )

    assert has_element?(view, "select#setting_oneoffs_cover_style option[value=ember]")
    assert has_element?(view, "select#setting_oneoffs_cover_style option[value=sunrise]")

    view
    |> form("#settings-form",
      setting: %{oneoffs_category: "Business", oneoffs_cover_style: "slate"}
    )
    |> render_submit()

    s = Settings.get()
    assert {s.oneoffs_category, s.oneoffs_cover_style} == {"Business", "slate"}
  end

  test "shows a cover preview as a data URL", %{conn: conn} do
    {:ok, view, _} = live(conn, ~p"/settings")
    # The preview is rendered right after mount by the LiveView itself.
    _ = render(view)
    assert has_element?(view, "#oneoffs-cover-preview-img[src^='data:image/jpeg;base64,']")
  end
end
