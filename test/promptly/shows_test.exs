defmodule Promptly.ShowsTest do
  use Promptly.DataCase

  alias Promptly.{Episodes, Shows}

  defp show!(name, attrs \\ %{}) do
    {:ok, show} = Shows.create_show(Map.merge(%{name: name}, attrs))
    show
  end

  describe "shows" do
    test "generates a slug and keeps it unique" do
      assert %{slug: "backyard-astronomy"} = show!("Backyard Astronomy!")
      assert %{slug: "backyard-astronomy-2"} = show!("Backyard Astronomy")
      assert %{slug: "backyard-astronomy-3"} = show!("backyard  astronomy")
      assert %{slug: "cafe-creme"} = show!("Café Crème")
      assert %{slug: "show"} = show!("!!!")
    end

    test "requires a name" do
      assert {:error, cs} = Shows.create_show(%{name: " "})
      assert "can't be blank" in errors_on(cs).name
    end

    test "an explicit duplicate slug is an error, not silently changed" do
      show!("One", %{slug: "taken"})
      assert {:error, cs} = Shows.create_show(%{name: "Two", slug: "taken"})
      assert "has already been taken" in errors_on(cs).slug
    end

    test "update keeps the slug unless a new one is given" do
      show = show!("Old Name")

      assert {:ok, %{slug: "old-name", name: "New Name"}} =
               Shows.update_show(show, %{name: "New Name"})

      assert {:ok, %{slug: "old-name"}} = Shows.update_show(show, %{slug: ""})
      assert {:ok, %{slug: "fresh-slug"}} = Shows.update_show(show, %{slug: "Fresh Slug"})
    end

    test "list, get, publishable" do
      a = show!("Alpha", %{publishable: true})
      b = show!("beta")
      assert Enum.map(Shows.list_shows(), & &1.id) == [a.id, b.id]
      assert Enum.map(Shows.list_publishable(), & &1.id) == [a.id]
      assert Shows.get_show!(a.id).slug == "alpha"
      assert Shows.get_show_by_slug("beta").id == b.id
      assert Shows.get_show(-1) == nil
    end

    test "intro and outro clips" do
      {:ok, clip} = Promptly.Library.create_clip(%{name: "Theme", kind: "intro", file: "x.wav"})
      show = show!("S")
      assert {:ok, s} = Shows.set_intro_clip(show, clip.id)
      assert s.intro_clip.id == clip.id
      assert {:ok, s} = Shows.set_outro_clip(s, clip.id)
      assert s.outro_clip.id == clip.id
      assert {:ok, s} = Shows.set_intro_clip(s, nil)
      assert s.intro_clip == nil
    end

    test "delete turns episodes into one-offs and removes show-only data" do
      show = show!("Doomed")
      other = show!("Other")
      {:ok, ep} = Episodes.create_episode(%{script: "x", show_id: show.id})

      {:ok, _} =
        Shows.create_pronunciation(%{term: "GPU", spoken: "gee pee you", show_id: show.id})

      {:ok, _} = Shows.create_pronunciation(%{term: "GPU", spoken: "shared"})
      {:ok, _} = Promptly.Voices.remember("Mara", show.id, "v1")
      {:ok, _} = Promptly.Library.remember_cue("music", show.id, :drop)

      assert {:ok, _} = Shows.delete_show(show)

      ep = Episodes.get_episode!(ep.id)
      assert ep.show_id == nil and ep.one_off and ep.number == nil
      assert [%{spoken: "shared"}] = Shows.list_pronunciations(nil)
      assert Promptly.Voices.remembered_voice("Mara", nil) == "v1"
      assert Promptly.Library.remembered_cue("music", nil) == nil
      assert Shows.get_show(other.id)
    end
  end

  describe "pronunciations" do
    test "CRUD with validation" do
      assert {:error, cs} = Shows.create_pronunciation(%{term: "", spoken: ""})
      assert %{term: _, spoken: _} = errors_on(cs)

      {:ok, p} = Shows.create_pronunciation(%{term: " SQL ", spoken: " sequel "})
      assert %{term: "SQL", spoken: "sequel"} = p
      assert {:ok, p} = Shows.update_pronunciation(p, %{spoken: "ess queue ell"})
      assert Shows.get_pronunciation!(p.id).spoken == "ess queue ell"
      assert {:ok, _} = Shows.delete_pronunciation(p)
      assert Shows.list_pronunciations(nil) == []
    end

    test "terms are unique per list, case-insensitively" do
      show = show!("S")
      {:ok, _} = Shows.create_pronunciation(%{term: "SQL", spoken: "sequel"})
      assert {:error, cs} = Shows.create_pronunciation(%{term: "sql", spoken: "x"})
      assert "already exists in this list" in errors_on(cs).term
      # same term in a show list is fine
      assert {:ok, _} = Shows.create_pronunciation(%{term: "sql", spoken: "x", show_id: show.id})
    end

    test "pronunciation_map: show beats shared, case-insensitive, longest term first" do
      show = show!("S")
      {:ok, _} = Shows.create_pronunciation(%{term: "SQL", spoken: "sequel"})
      {:ok, _} = Shows.create_pronunciation(%{term: "GPU", spoken: "gee pee you"})
      {:ok, _} = Shows.create_pronunciation(%{term: "Nvidia GPU", spoken: "en vidia gee pee you"})

      {:ok, _} =
        Shows.create_pronunciation(%{term: "sql", spoken: "ess queue ell", show_id: show.id})

      assert Shows.pronunciation_map(nil) == [
               {"Nvidia GPU", "en vidia gee pee you"},
               {"GPU", "gee pee you"},
               {"SQL", "sequel"}
             ]

      assert Shows.pronunciation_map(show.id) == [
               {"Nvidia GPU", "en vidia gee pee you"},
               {"GPU", "gee pee you"},
               {"sql", "ess queue ell"}
             ]
    end
  end
end
