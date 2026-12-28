defmodule PromptlyWeb.Api.ShowsTest do
  use PromptlyWeb.ConnCase

  import Mox
  import PromptlyWeb.ApiHelpers

  alias Promptly.{Episodes, Shows, Voices}
  alias Promptly.TTS.ClientMock, as: TTSMock

  setup :verify_on_exit!

  setup do
    Voices.clear_cache()
    :ok
  end

  defp voices(list), do: stub(TTSMock, :voices, fn _ -> {:ok, list} end)
  defp voice(id, name), do: %{id: id, name: name, description: "", language: "en", audio_url: nil}

  test "lists shows with counts and remembered voices, with names from the Studio", %{conn: conn} do
    {:ok, a} = Shows.create_show(%{name: "Backyard Astronomy", publishable: true})
    {:ok, b} = Shows.create_show(%{name: "Cooking"})
    {:ok, _} = Episodes.create_episode(%{script: "x", show_id: a.id})
    {:ok, _} = Episodes.create_episode(%{script: "y", show_id: a.id})
    {:ok, _} = Episodes.create_episode(%{script: "one-off", show_id: nil})

    {:ok, _} = Voices.remember("Mara", a.id, "v-mara")
    {:ok, _} = Voices.remember("Theo", nil, "v-theo-shared")
    voices([voice("v-mara", "Marlowe"), voice("v-theo-shared", "Dex")])

    %{"data" => [first, second]} = conn |> api_get("/api/v1/shows") |> json_response(200)

    assert %{
             "id" => id_a,
             "name" => "Backyard Astronomy",
             "slug" => slug,
             "publishable" => true,
             "episode_count" => 2
           } = first

    assert id_a == a.id
    assert slug == a.slug

    # the show's own pick, plus the shared pick as a fallback
    assert [
             %{
               "character_name" => "Mara",
               "voice_id" => "v-mara",
               "voice_name" => "Marlowe",
               "scope" => "show"
             },
             %{
               "character_name" => "Theo",
               "voice_id" => "v-theo-shared",
               "voice_name" => "Dex",
               "scope" => "shared"
             }
           ] = Enum.sort_by(first["cast"], & &1["character_name"])

    # remembering for a show also remembers for the shared list
    assert %{"id" => id_b, "episode_count" => 0, "publishable" => false} = second
    assert id_b == b.id
    assert Enum.map(second["cast"], & &1["character_name"]) |> Enum.sort() == ["Mara", "Theo"]
  end

  test "a show's pick beats the shared pick of the same character", %{conn: conn} do
    {:ok, a} = Shows.create_show(%{name: "A"})
    {:ok, _} = Voices.remember("Mara", nil, "v-shared")
    {:ok, _} = Voices.remember("Mara", a.id, "v-own")
    voices([voice("v-own", "Own"), voice("v-shared", "Shared")])

    %{"data" => [show]} = conn |> api_get("/api/v1/shows") |> json_response(200)
    assert [%{"voice_id" => "v-own", "scope" => "show"}] = show["cast"]
  end

  test "names are simply left out when the Studio is down", %{conn: conn} do
    {:ok, a} = Shows.create_show(%{name: "A"})
    {:ok, _} = Voices.remember("Mara", a.id, "v-mara")
    stub(TTSMock, :voices, fn _ -> {:error, :econnrefused} end)

    %{"data" => [show]} = conn |> api_get("/api/v1/shows") |> json_response(200)
    assert [entry] = Enum.filter(show["cast"], &(&1["scope"] == "show"))
    assert entry["voice_id"] == "v-mara"
    refute Map.has_key?(entry, "voice_name")
  end

  test "an empty install lists nothing", %{conn: conn} do
    assert %{"data" => []} = conn |> api_get("/api/v1/shows") |> json_response(200)
  end
end
