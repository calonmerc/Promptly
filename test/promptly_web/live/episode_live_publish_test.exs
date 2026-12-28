defmodule PromptlyWeb.EpisodeLivePublishTest do
  use PromptlyWeb.ConnCase

  import Phoenix.LiveViewTest
  import Mox

  alias Promptly.Episodes.Episode
  alias Promptly.Publishing
  alias Promptly.Publishing.Publication
  alias Promptly.Rendering.Version
  alias Promptly.Repo
  alias Promptly.Settings
  alias Promptly.Shows.Show
  alias Promptly.Storage.ObjectStorageMock, as: Mock
  alias Promptly.Storage.S3

  setup :verify_on_exit!

  setup do
    stub(Mock, :public_url, fn settings, key -> S3.public_url(settings, key) end)
    stub(Mock, :put, fn _settings, _key, _body, _type -> :ok end)
    stub(Mock, :delete, fn _settings, _key -> :ok end)

    dir = Path.join(Promptly.Paths.data_dir(), "ui_publish_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)

    on_exit(fn ->
      File.rm_rf!(dir)
      File.rm(Path.join(Promptly.Paths.data_dir(), "feed_covers.json"))
    end)

    {:ok, dir: dir}
  end

  defp configure_s3 do
    {:ok, _} =
      Settings.update(%{
        s3_endpoint: "https://s3.example.test",
        s3_bucket: "pods",
        s3_access_key: "AK",
        s3_secret_key: "SK",
        s3_public_base_url: "https://cdn.example.test/pods",
        s3_prefix: "promptly",
        oneoffs_title: "One-offs",
        oneoffs_author: "Kyle",
        oneoffs_owner_email: "kyle@example.test",
        oneoffs_category: "Technology"
      })
  end

  defp show!(attrs \\ %{}) do
    Repo.insert!(
      struct!(
        Show,
        Map.merge(
          %{
            name: "Backyard Astronomy",
            slug: "backyard",
            description: "Stars",
            author: "Mara",
            owner_email: "mara@example.test",
            category: "Astronomy",
            language: "en",
            publishable: true
          },
          attrs
        )
      )
    )
  end

  defp episode!(attrs),
    do: Repo.insert!(struct!(Episode, Map.merge(%{title: "Binoculars", number: 1}, attrs)))

  defp version!(dir, episode, number) do
    mp3 = Path.join(dir, "ep#{episode.id}-v#{number}.mp3")
    content = "MP3-#{number}"
    File.write!(mp3, content)

    Repo.insert!(%Version{
      episode_id: episode.id,
      number: number,
      mp3_file: mp3,
      duration_ms: 65_000,
      size_bytes: byte_size(content)
    })
  end

  test "a private show shows the no-feed message and no publish buttons", %{conn: conn, dir: dir} do
    configure_s3()
    show = show!(%{publishable: false})
    ep = episode!(%{show_id: show.id})
    v = version!(dir, ep, 1)

    {:ok, view, html} = live(conn, ~p"/episodes/#{ep.id}/publish")
    assert html =~ "This show is private; it has no feed"
    assert has_element?(view, "#private-show")
    refute has_element?(view, "#publish-#{v.id}")
    assert has_element?(view, "#nav-episodes[aria-current=page]")
  end

  test "without S3 it links to settings and disables publishing", %{conn: conn, dir: dir} do
    show = show!()
    ep = episode!(%{show_id: show.id})
    v = version!(dir, ep, 1)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/publish")
    assert has_element?(view, "#s3-missing")
    assert has_element?(view, "#settings-link[href='/settings']")
    assert has_element?(view, "#publish-#{v.id}[disabled]")
  end

  test "shows the owner email warning and feed readiness warnings", %{conn: conn} do
    configure_s3()
    show = show!(%{owner_email: nil, description: nil})
    ep = episode!(%{show_id: show.id})

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/publish")
    assert has_element?(view, "#owner-email-warning", Publishing.owner_email_warning())
    assert has_element?(view, "#feed-warnings", "Owner email is required.")
    assert has_element?(view, "#feed-warnings", "Description is required.")
    assert has_element?(view, "#feed-warnings", "Upload channel artwork")
    refute has_element?(view, "#feed-warnings", "S3")

    assert has_element?(
             view,
             "#feed-url",
             "https://cdn.example.test/pods/promptly/feeds/backyard.xml"
           )
  end

  test "publish, newer-version note, republish and unpublish", %{conn: conn, dir: dir} do
    configure_s3()
    show = show!()
    ep = episode!(%{show_id: show.id})
    v1 = version!(dir, ep, 1)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/publish")
    assert has_element?(view, "#not-published")
    refute has_element?(view, "#unpublish-#{v1.id}")

    # nothing publishes until the button is pressed
    assert :unpublished = Publishing.status(ep.id)

    view |> element("#publish-#{v1.id}") |> render_click()
    assert {:published, %Publication{audio_key: key}} = Publishing.status(ep.id)
    assert has_element?(view, "#publish-notice", "Version 1 is published")
    assert has_element?(view, "#published-badge-#{v1.id}")
    assert has_element?(view, "#unpublish-#{v1.id}")
    assert has_element?(view, "#audio-url", "https://cdn.example.test/pods/promptly/" <> key)
    refute has_element?(view, "#newer-version-note")

    v2 = version!(dir, ep, 2)
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/publish")
    assert has_element?(view, "#newer-version-note", "does not replace the published one")
    assert has_element?(view, "#published-badge-#{v1.id}")
    refute has_element?(view, "#published-badge-#{v2.id}")

    view |> element("#publish-#{v2.id}") |> render_click()
    assert has_element?(view, "#published-badge-#{v2.id}")
    refute has_element?(view, "#published-badge-#{v1.id}")
    refute has_element?(view, "#newer-version-note")

    view |> element("#unpublish-#{v2.id}") |> render_click()
    assert :unpublished = Publishing.status(ep.id)
    assert has_element?(view, "#publish-notice", "unpublished")
    assert has_element?(view, "#publish-#{v2.id}")
  end

  test "a one-off uses the one-offs feed", %{conn: conn, dir: dir} do
    configure_s3()
    ep = episode!(%{one_off: true, number: nil})
    _ = version!(dir, ep, 1)

    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/publish")
    assert has_element?(view, "#feed-url", "feeds/one-offs.xml")
    refute has_element?(view, "#private-show")
  end

  test "publish errors are readable", %{conn: conn, dir: dir} do
    configure_s3()
    show = show!()
    ep = episode!(%{show_id: show.id})
    v = version!(dir, ep, 1)

    File.rm!(v.mp3_file)
    {:ok, view, _} = live(conn, ~p"/episodes/#{ep.id}/publish")
    view |> element("#publish-#{v.id}") |> render_click()
    assert has_element?(view, "#publish-notice", "missing from disk")

    File.write!(v.mp3_file, "MP3-1")
    stub(Mock, :put, fn _, _, _, _ -> {:error, :boom} end)
    view |> element("#publish-#{v.id}") |> render_click()
    assert has_element?(view, "#publish-notice", "Publishing failed")
    assert :unpublished = Publishing.status(ep.id)
  end

  test "error_text maps every documented error" do
    alias PromptlyWeb.EpisodeLive.Publish

    for e <- [
          :episode_not_found,
          :version_not_found,
          :version_not_in_episode,
          :private_show,
          :not_published,
          :s3_not_configured,
          :version_size_missing,
          {:missing_file, "x"},
          {:size_mismatch, 1, 2}
        ] do
      refute Publish.error_text(e) =~ "inspect"
      refute Publish.error_text(e) =~ "{"
    end
  end

  test "an unknown episode redirects home", %{conn: conn} do
    assert {:error, {:live_redirect, %{to: "/"}}} = live(conn, ~p"/episodes/999999/publish")
  end
end
