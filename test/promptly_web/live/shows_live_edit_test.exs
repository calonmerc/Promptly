defmodule PromptlyWeb.ShowsLiveEditTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest
  import Mox

  alias Promptly.{Library, Publishing, Repo, Shows}
  alias Promptly.Episodes.Episode
  alias Promptly.Storage.ObjectStorageMock

  setup :verify_on_exit!

  setup do
    dir = Path.join(System.tmp_dir!(), "promptly-show-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    old = Application.get_env(:promptly, :data_dir)
    Application.put_env(:promptly, :data_dir, dir)

    on_exit(fn ->
      Application.put_env(:promptly, :data_dir, old)
      File.rm_rf(dir)
    end)

    :ok
  end

  describe "new" do
    test "renders the form with warning, category and style options", %{conn: conn} do
      {:ok, view, html} = live(conn, ~p"/shows/new")
      assert has_element?(view, "#nav-shows[aria-current=page]")
      assert html =~ Publishing.owner_email_warning()
      assert html =~ "Private shows have no feed"

      # grouped categories with subcategories
      assert has_element?(view, "#show_category optgroup[label=Arts] option[value=Books]")

      assert has_element?(
               view,
               "#show_category optgroup[label=Technology] option[value=Technology]"
             )

      for style <- Promptly.Rendering.Cover.styles() do
        assert has_element?(view, "#show_cover_style option[value=#{style}]")
      end

      assert has_element?(view, "#show_intro_clip_id option", "None")
      refute has_element?(view, "#delete-show")
      refute has_element?(view, "#section-pronunciations")
    end

    test "slug follows the name until edited by hand", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/shows/new")

      view
      |> form("#show-form")
      |> render_change(%{_target: ["show", "name"], show: %{name: "Backyard Astronomy!"}})

      assert has_element?(view, "#show_slug[value=backyard-astronomy]")

      view
      |> form("#show-form")
      |> render_change(%{_target: ["show", "slug"], show: %{slug: "stars"}})

      view
      |> form("#show-form")
      |> render_change(%{_target: ["show", "name"], show: %{name: "Other"}})

      assert has_element?(view, "#show_slug[value=stars]")
    end

    test "shows a real cover preview as a data URL", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/shows/new")
      render_async(view, 10_000)
      assert has_element?(view, "#cover-preview-img[src^='data:image/jpeg;base64,']")

      view |> form("#show-form", show: %{name: "Zed", cover_style: "ember"}) |> render_change()
      render_async(view, 10_000)
      assert has_element?(view, "#cover-preview-img[src^='data:image/jpeg;base64,']")
    end

    test "creates a show and redirects to its page", %{conn: conn} do
      {:ok, intro} = Library.create_clip(%{name: "Opening", kind: "intro", file: "i.wav"})
      {:ok, _} = Library.create_clip(%{name: "Closing", kind: "outro", file: "o.wav"})
      {:ok, view, _} = live(conn, ~p"/shows/new")

      # kind filtering of the clip selects
      assert has_element?(view, "#show_intro_clip_id option", "Opening")
      refute has_element?(view, "#show_intro_clip_id option", "Closing")
      assert has_element?(view, "#show_outro_clip_id option", "Closing")

      view
      |> form("#show-form")
      |> render_change(%{_target: ["show", "name"], show: %{name: "Night Sky"}})

      view
      |> form("#show-form",
        show: %{
          description: "Stars",
          author: "Mara",
          owner_email: "m@example.test",
          category: "Science",
          language: "en",
          publishable: "true",
          cover_style: "forest",
          intro_clip_id: intro.id
        }
      )
      |> render_submit()

      show = Shows.get_show_by_slug("night-sky")
      assert show.name == "Night Sky"

      assert {show.author, show.category, show.publishable, show.cover_style} ==
               {"Mara", "Science", true, "forest"}

      assert show.intro_clip_id == intro.id
      assert_redirect(view, ~p"/shows/#{show.id}")
    end

    test "shows errors and does not create without a name", %{conn: conn} do
      {:ok, view, _} = live(conn, ~p"/shows/new")
      html = view |> form("#show-form", show: %{name: "", slug: ""}) |> render_submit()
      assert html =~ "can&#39;t be blank"
      assert Shows.list_shows() == []
    end
  end

  describe "edit" do
    setup do
      {:ok, show} =
        Shows.create_show(%{name: "Backyard", author: "Mara", owner_email: "m@example.test"})

      %{show: show}
    end

    test "unknown show redirects to the list", %{conn: conn} do
      assert {:error, {:live_redirect, %{to: "/shows"}}} = live(conn, ~p"/shows/9999")
      assert {:error, {:live_redirect, %{to: "/shows"}}} = live(conn, ~p"/shows/abc")
    end

    test "saves changes but keeps the slug when the name changes", %{conn: conn, show: show} do
      {:ok, view, _} = live(conn, ~p"/shows/#{show.id}")
      assert has_element?(view, "#show_slug[value=backyard]")

      view
      |> form("#show-form")
      |> render_change(%{_target: ["show", "name"], show: %{name: "Renamed"}})

      assert has_element?(view, "#show_slug[value=backyard]")

      view
      |> form("#show-form", show: %{name: "Renamed", description: "New text"})
      |> render_submit()

      updated = Shows.get_show!(show.id)

      assert {updated.name, updated.slug, updated.description} ==
               {"Renamed", "backyard", "New text"}

      assert render(view) =~ "Show saved."
    end

    test "delete turns episodes into one-offs", %{conn: conn, show: show} do
      ep =
        Repo.insert!(%Episode{
          title: "E",
          status: "draft",
          show_id: show.id,
          number: 1,
          source_script: "x"
        })

      {:ok, view, _} = live(conn, ~p"/shows/#{show.id}")
      assert render(view) =~ "data-confirm"
      view |> element("#delete-show") |> render_click()
      assert_redirect(view, ~p"/shows")
      assert Shows.get_show(show.id) == nil
      assert Repo.get!(Episode, ep.id).show_id == nil
    end

    test "lists the show's episodes with links", %{conn: conn, show: show} do
      ep =
        Repo.insert!(%Episode{
          title: "Moons",
          status: "draft",
          show_id: show.id,
          number: 2,
          source_script: "x"
        })

      {:ok, view, _} = live(conn, ~p"/shows/#{show.id}")
      assert has_element?(view, "#show-episodes a[href='/episodes/#{ep.id}/review']", "Moons")
      assert has_element?(view, "#show-episodes a[href='/episodes/#{ep.id}/publish']")
    end

    test "pronunciations: add, edit, delete for this show only", %{conn: conn, show: show} do
      {:ok, _} = Shows.create_pronunciation(%{term: "Shared", spoken: "shared"})
      {:ok, view, html} = live(conn, ~p"/shows/#{show.id}")
      assert html =~ "Pronunciations for this show"
      refute html =~ "Shared</span>"

      view
      |> form("#show-pron-form", pronunciation: %{term: "Orion", spoken: "oh rye un"})
      |> render_submit()

      [p] = Shows.list_pronunciations(show.id)
      assert {p.term, p.spoken} == {"Orion", "oh rye un"}
      assert length(Shows.list_pronunciations(nil)) == 1

      view |> element("#edit-pron-#{p.id}") |> render_click()
      view |> form("#show-pron-form", pronunciation: %{spoken: "o rion"}) |> render_submit()
      assert Shows.get_pronunciation!(p.id).spoken == "o rion"

      view |> element("#delete-pron-#{p.id}") |> render_click()
      assert Shows.list_pronunciations(show.id) == []
    end

    test "private show has no feed section", %{conn: conn, show: show} do
      {:ok, view, _} = live(conn, ~p"/shows/#{show.id}")
      refute has_element?(view, "#section-feed")
    end

    test "publishable show lists the feed URL and what is missing", %{conn: conn, show: show} do
      {:ok, show} = Shows.update_show(show, %{publishable: true})

      stub(ObjectStorageMock, :public_url, fn _setting, key -> "https://cdn.test/#{key}" end)

      {:ok, view, _} = live(conn, ~p"/shows/#{show.id}")
      assert has_element?(view, "#section-feed")
      url = Publishing.feed_url(show)
      assert has_element?(view, "#feed-url[href='#{url}']")
      assert has_element?(view, "#feed-problems", "Storage (S3) is not fully configured.")
      assert has_element?(view, "#feed-problems", "Description is required.")
      refute has_element?(view, "#feed-ready")
    end
  end
end
