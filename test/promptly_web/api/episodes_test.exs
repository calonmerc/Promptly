defmodule PromptlyWeb.Api.EpisodesTest do
  use PromptlyWeb.ConnCase

  use Oban.Testing,
    repo: Promptly.Repo,
    engine: Oban.Engines.Lite,
    notifier: Oban.Notifiers.Isolated

  import Mox
  import PromptlyWeb.ApiHelpers

  alias Promptly.{Episodes, Paths, Repo, Settings, Shows, Voices}
  alias Promptly.AI.ClientMock
  alias Promptly.Pipeline.Worker
  alias Promptly.Publishing.Publication
  alias Promptly.Rendering.Version
  alias Promptly.Rendering.Worker, as: RenderWorker
  alias Promptly.Storage.ObjectStorageMock, as: StorageMock
  alias Promptly.Storage.S3
  alias Promptly.TTS.ClientMock, as: TTSMock

  setup :verify_on_exit!

  @script "MARA: Okay, confession.\n[music]\nTHEO: Of course you did."

  setup do
    Voices.clear_cache()
    {:ok, _} = Settings.update(%{ai_base_url: "http://ai.test/v1", ai_model: "m"})

    stub(TTSMock, :voices, fn _ ->
      {:ok,
       [
         %{id: "v-mara", name: "Marlowe", description: "", language: "en", audio_url: nil},
         %{id: "v-theo", name: "Dex", description: "", language: "en", audio_url: nil}
       ]}
    end)

    {:ok, show} = Shows.create_show(%{name: "Backyard", publishable: true})
    %{show: show}
  end

  defp stub_ai do
    reply =
      Jason.encode!(%{
        "title" => "Binoculars",
        "summary" => "Binoculars first.",
        "show_notes" => "Notes.",
        "characters" => [
          %{"name" => "Mara", "description" => "host", "personality" => "", "voice_hint" => ""},
          %{"name" => "Theo", "description" => "host", "personality" => "", "voice_hint" => ""}
        ],
        "lines" => [
          line("Mara", "Okay, confession."),
          %{
            "kind" => "cue",
            "character" => nil,
            "source_text" => "[music]",
            "spoken_text" => nil,
            "delivery" => nil,
            "gap_ms" => 300
          },
          line("Theo", "Of course you did.")
        ]
      })

    stub(ClientMock, :chat, fn _, _, _ ->
      {:ok, %{content: reply, raw: reply, finish_reason: "stop"}}
    end)
  end

  defp line(c, text) do
    %{
      "kind" => "speech",
      "character" => c,
      "source_text" => text,
      "spoken_text" => text,
      "delivery" => nil,
      "gap_ms" => 300
    }
  end

  defp remember_cast(show) do
    {:ok, _} = Voices.remember("Mara", show.id, "v-mara")
    {:ok, _} = Voices.remember("Theo", show.id, "v-theo")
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

  defp stub_storage(opts \\ []) do
    put = opts[:put] || fn _s, _k, _b, _t -> :ok end

    stub(StorageMock, :put, fn s, k, b, t -> put.(s, k, b, t) end)
    stub(StorageMock, :delete, fn _s, _k -> :ok end)
    stub(StorageMock, :head, fn _s, _k -> {:error, :not_found} end)
    stub(StorageMock, :public_url, fn s, k -> S3.public_url(s, k) end)
  end

  defp version!(episode, number \\ 1) do
    dir = Path.join(Paths.data_dir(), "api_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    mp3 = Path.join(dir, "ep.mp3")
    File.write!(mp3, "MP3-#{number}")

    Repo.insert!(%Version{
      episode_id: episode.id,
      number: number,
      mp3_file: mp3,
      duration_ms: 1000,
      size_bytes: byte_size("MP3-#{number}")
    })
  end

  defp ep!(attrs \\ %{}) do
    {:ok, ep} = Episodes.create_episode(%{script: @script, show_id: attrs[:show_id]})
    {:ok, ep} = Episodes.update_episode(ep, Map.drop(attrs, [:show_id]))
    ep
  end

  defp create(conn, body), do: api_post(conn, "/api/v1/episodes", body)

  ## POST /episodes

  describe "POST /api/v1/episodes" do
    test "a show with remembered voices runs all the way to a queued render", %{
      conn: conn,
      show: show
    } do
      remember_cast(show)
      stub_ai()

      body =
        conn
        |> create(%{script: @script, show: show.slug, drop_unmatched_cues: true})
        |> json_response(202)

      assert %{"data" => %{"id" => id, "status" => "draft", "pipeline" => "running"} = data} =
               body

      assert data["show"] == %{"id" => show.id, "name" => "Backyard", "slug" => show.slug}
      assert data["auto_render"] == true
      assert data["auto_publish"] == false
      assert data["publication"]["published"] == false
      assert_enqueued(worker: Worker, args: %{episode_id: id})

      # Run the background job (the AI client is mocked).
      assert :ok = perform_job(Worker, %{episode_id: id})

      %{"data" => ep} = build_conn() |> api_get("/api/v1/episodes/#{id}") |> json_response(200)
      assert ep["status"] == "reviewed"
      assert ep["title"] == "Binoculars"
      assert ep["lines_count"] == 3

      assert Enum.sort_by(ep["characters"], & &1["name"]) |> Enum.map(& &1["voice_id"]) ==
               ["v-mara", "v-theo"]

      # rendering was handed to the render worker (not run: it needs the TTS Studio and ffmpeg)
      assert_enqueued(worker: RenderWorker, args: %{episode_id: id})
    end

    test "waits, and says why, when a voice is not remembered; then continue resumes", %{
      conn: conn,
      show: show
    } do
      {:ok, _} = Voices.remember("Mara", show.id, "v-mara")
      stub_ai()

      %{"data" => %{"id" => id}} =
        conn |> create(%{script: @script, show: "#{show.id}"}) |> json_response(202)

      assert :ok = perform_job(Worker, %{episode_id: id})

      %{"data" => ep} = build_conn() |> api_get("/api/v1/episodes/#{id}") |> json_response(200)
      assert ep["pipeline"] == "waiting"
      assert ep["status"] == "analyzed"
      assert ep["pipeline_note"] =~ "Theo"

      {:ok, _} = Voices.remember("Theo", show.id, "v-theo")
      # no second analysis
      expect(ClientMock, :chat, 0, fn _, _, _ -> flunk("analyzed twice") end)

      resp =
        build_conn()
        |> api_post("/api/v1/episodes/#{id}/continue", %{drop_unmatched_cues: true})
        |> json_response(202)

      assert resp["data"]["pipeline"] == "running"
      assert resp["data"]["status"] == "analyzed"
      assert :ok = perform_job(Worker, %{episode_id: id})
      assert Episodes.get_episode!(id).status == "reviewed"
    end

    test "a one-off needs no show", %{conn: conn} do
      stub_ai()

      body =
        conn |> create(%{script: @script, show: nil, auto_render: false}) |> json_response(202)

      assert %{"show" => nil, "one_off" => true, "number" => nil, "auto_render" => false} =
               body["data"]
    end

    test "auto_publish is accepted when it can work, and implies rendering", %{
      conn: conn,
      show: show
    } do
      configure_s3()

      body =
        conn
        |> create(%{script: @script, show: show.slug, auto_publish: true, auto_render: false})
        |> json_response(202)

      assert %{"auto_publish" => true, "auto_render" => true} = body["data"]
    end

    test "auto_publish is refused for a private show", %{conn: conn} do
      configure_s3()
      {:ok, private} = Shows.create_show(%{name: "Private", publishable: false})

      message =
        conn
        |> create(%{script: @script, show: private.slug, auto_publish: true})
        |> assert_error(422, "invalid")

      assert message =~ "private"
      assert Episodes.list_episodes() == []
    end

    test "auto_publish is refused when S3 is not configured", %{conn: conn, show: show} do
      message =
        conn
        |> create(%{script: @script, show: show.slug, auto_publish: true})
        |> assert_error(422, "invalid")

      assert message =~ "S3"
    end

    test "unknown show is a 404", %{conn: conn} do
      conn |> create(%{script: @script, show: "nope"}) |> assert_error(404, "not_found")
      build_conn() |> create(%{script: @script, show: "99999"}) |> assert_error(404, "not_found")
      assert Episodes.list_episodes() == []
    end

    test "validation errors use the Error schema", %{conn: conn} do
      m1 = conn |> create(%{show: "x"}) |> assert_error(422, "invalid_request")
      assert m1 =~ "script"

      build_conn() |> create(%{script: ""}) |> assert_error(422, "invalid_request")
      build_conn() |> create(%{script: 5}) |> assert_error(422, "invalid_request")

      build_conn()
      |> create(%{script: "x", auto_render: "maybe"})
      |> assert_error(422, "invalid_request")

      build_conn() |> create(%{script: "x", surprise: 1}) |> assert_error(422, "invalid_request")
      assert Episodes.list_episodes() == []
    end

    test "a blank script is rejected with a readable message", %{conn: conn} do
      message = conn |> create(%{script: "   \n "}) |> assert_error(422, "invalid")
      assert message =~ "script can't be blank"
      assert Episodes.list_episodes() == []
    end

    test "a request without a JSON body is a validation error", %{conn: conn} do
      conn |> api_post("/api/v1/episodes") |> assert_error(422, "invalid_request")
    end
  end

  ## GET /episodes

  describe "GET /api/v1/episodes" do
    setup %{show: show} do
      {:ok, other} = Shows.create_show(%{name: "Other"})
      a1 = ep!(%{show_id: show.id, status: "reviewed", pipeline: "done"})
      a2 = ep!(%{show_id: show.id, status: "analyzed", pipeline: "waiting"})
      b1 = ep!(%{show_id: other.id})
      o1 = ep!(%{status: "cast", pipeline: "failed"})
      %{other: other, a1: a1, a2: a2, b1: b1, o1: o1}
    end

    defp ids(conn), do: for(e <- json_response(conn, 200)["data"], do: e["id"])

    test "lists everything, newest first, with paging meta", ctx do
      body = ctx.conn |> api_get("/api/v1/episodes") |> json_response(200)
      assert Enum.map(body["data"], & &1["id"]) == [ctx.o1.id, ctx.b1.id, ctx.a2.id, ctx.a1.id]
      assert body["meta"] == %{"total" => 4, "limit" => 50, "offset" => 0}

      assert %{"status" => "cast", "pipeline" => "failed", "one_off" => true, "show" => nil} =
               hd(body["data"])

      assert hd(body["data"])["published"] == false
    end

    test "filters by show slug and by show id", ctx do
      assert ctx.conn |> api_get("/api/v1/episodes?show=#{ctx.show.slug}") |> ids() ==
               [ctx.a2.id, ctx.a1.id]

      assert build_conn() |> api_get("/api/v1/episodes?show=#{ctx.other.id}") |> ids() ==
               [ctx.b1.id]
    end

    test "filters by one_off, status and pipeline", ctx do
      assert ctx.conn |> api_get("/api/v1/episodes?one_off=true") |> ids() == [ctx.o1.id]

      assert build_conn() |> api_get("/api/v1/episodes?one_off=false") |> ids() ==
               [ctx.b1.id, ctx.a2.id, ctx.a1.id]

      assert build_conn() |> api_get("/api/v1/episodes?status=reviewed") |> ids() == [ctx.a1.id]
      assert build_conn() |> api_get("/api/v1/episodes?pipeline=waiting") |> ids() == [ctx.a2.id]

      assert build_conn()
             |> api_get("/api/v1/episodes?show=#{ctx.show.slug}&status=analyzed&pipeline=waiting")
             |> ids() == [ctx.a2.id]

      assert build_conn() |> api_get("/api/v1/episodes?pipeline=running") |> ids() == []
    end

    test "limit and offset", ctx do
      body = ctx.conn |> api_get("/api/v1/episodes?limit=2&offset=1") |> json_response(200)
      assert Enum.map(body["data"], & &1["id"]) == [ctx.b1.id, ctx.a2.id]
      assert body["meta"] == %{"total" => 4, "limit" => 2, "offset" => 1}
    end

    test "shows whether an episode is published", ctx do
      v = version!(ctx.a1)

      Repo.insert!(%Publication{
        guid: Ecto.UUID.generate(),
        episode_id: ctx.a1.id,
        version_id: v.id,
        audio_key: "episodes/x.mp3",
        published_at: DateTime.utc_now(:second)
      })

      data = ctx.conn |> api_get("/api/v1/episodes") |> json_response(200) |> Map.fetch!("data")
      assert Map.new(data, &{&1["id"], &1["published"]})[ctx.a1.id] == true
      assert Enum.count(data, & &1["published"]) == 1
    end

    test "bad parameters", ctx do
      ctx.conn |> api_get("/api/v1/episodes?show=nope") |> assert_error(404, "not_found")

      build_conn()
      |> api_get("/api/v1/episodes?limit=500")
      |> assert_error(422, "invalid_request")

      build_conn() |> api_get("/api/v1/episodes?limit=0") |> assert_error(422, "invalid_request")

      build_conn()
      |> api_get("/api/v1/episodes?offset=-1")
      |> assert_error(422, "invalid_request")

      build_conn()
      |> api_get("/api/v1/episodes?status=bogus")
      |> assert_error(422, "invalid_request")

      build_conn()
      |> api_get("/api/v1/episodes?pipeline=bogus")
      |> assert_error(422, "invalid_request")

      build_conn()
      |> api_get("/api/v1/episodes?one_off=maybe")
      |> assert_error(422, "invalid_request")
    end
  end

  ## GET /episodes/:id

  describe "GET /api/v1/episodes/:id" do
    test "returns the full episode, with versions and publication", %{conn: conn, show: show} do
      configure_s3()
      stub_storage()
      stub_ai()
      remember_cast(show)

      %{"data" => %{"id" => id}} =
        conn
        |> create(%{
          script: @script,
          show: show.slug,
          auto_render: false,
          drop_unmatched_cues: true
        })
        |> json_response(202)

      perform_job(Worker, %{episode_id: id})
      v = version!(Episodes.get_episode!(id))
      {:ok, _} = Promptly.Publishing.publish(id, v.id)

      %{"data" => ep} = build_conn() |> api_get("/api/v1/episodes/#{id}") |> json_response(200)

      assert %{
               "id" => ^id,
               "number" => 1,
               "title" => "Binoculars",
               "summary" => "Binoculars first.",
               "show_notes" => "Notes.",
               "status" => "reviewed",
               "pipeline" => "done",
               "auto_render" => false,
               "one_off" => false,
               "warnings" => [],
               "lines_count" => 3
             } = ep

      refute Map.has_key?(ep, "lines")

      assert [%{"name" => "Mara", "voice_id" => "v-mara", "description" => "host"}, _] =
               ep["characters"]

      assert [%{"audio_path" => path, "number" => 1, "cover_path" => nil} = ver] = ep["versions"]
      assert path == "/media/versions/#{v.id}"
      assert ver["id"] == v.id and ver["size_bytes"] == 5 and ver["duration_ms"] == 1000
      assert {:ok, _, _} = DateTime.from_iso8601(ver["created_at"])

      pub = ep["publication"]
      assert pub["published"] == true
      assert pub["version_id"] == v.id
      assert pub["feed_url"] == "https://cdn.example.test/pods/promptly/feeds/#{show.slug}.xml"
      assert pub["audio_url"] =~ ~r|^https://cdn.example.test/pods/promptly/episodes/ep\d+/v1-|
      assert {:ok, _, _} = DateTime.from_iso8601(pub["published_at"])
      assert {:ok, _, _} = DateTime.from_iso8601(ep["inserted_at"])
      assert {:ok, _, _} = DateTime.from_iso8601(ep["updated_at"])
    end

    test "include=lines adds the lines", %{conn: conn, show: show} do
      stub_ai()
      remember_cast(show)

      %{"data" => %{"id" => id}} =
        conn |> create(%{script: @script, show: show.slug}) |> json_response(202)

      perform_job(Worker, %{episode_id: id})

      %{"data" => %{"lines" => lines}} =
        build_conn() |> api_get("/api/v1/episodes/#{id}?include=lines") |> json_response(200)

      assert [
               %{"position" => _, "kind" => "speech", "character" => "Mara", "gap_ms" => 300} = l1,
               %{"kind" => "cue", "character" => nil, "cue_name" => _},
               %{"character" => "Theo"}
             ] = lines

      assert l1["source_text"] == "Okay, confession."
      assert l1["spoken_text"] == "Okay, confession."

      build_conn()
      |> api_get("/api/v1/episodes/#{id}?include=nope")
      |> assert_error(422, "invalid_request")
    end

    test "published URLs are null (not an error) when S3 was unconfigured afterwards", %{
      conn: conn
    } do
      ep = ep!()
      v = version!(ep)

      Repo.insert!(%Publication{
        guid: Ecto.UUID.generate(),
        episode_id: ep.id,
        version_id: v.id,
        audio_key: "a.mp3",
        published_at: DateTime.utc_now(:second)
      })

      %{"data" => %{"publication" => pub}} =
        conn |> api_get("/api/v1/episodes/#{ep.id}") |> json_response(200)

      assert %{"published" => true, "feed_url" => nil, "audio_url" => nil} = pub
    end

    test "unknown and malformed ids", %{conn: conn} do
      conn |> api_get("/api/v1/episodes/12345") |> assert_error(404, "not_found")
      build_conn() |> api_get("/api/v1/episodes/abc") |> assert_error(422, "invalid_request")
    end
  end

  ## POST /episodes/:id/continue

  describe "POST /api/v1/episodes/:id/continue" do
    test "unknown id", %{conn: conn} do
      conn |> api_post("/api/v1/episodes/999/continue") |> assert_error(404, "not_found")
    end

    test "is a 409 while the pipeline still has a job", %{conn: conn, show: show} do
      resp = conn |> create(%{script: @script, show: show.slug}) |> json_response(202)
      id = resp["data"]["id"]

      build_conn()
      |> api_post("/api/v1/episodes/#{id}/continue")
      |> assert_error(409, "already_running")
    end

    test "works without a body and can ask for auto_publish", %{conn: conn, show: show} do
      configure_s3()
      ep = ep!(%{show_id: show.id, pipeline: "waiting", pipeline_note: "x"})

      resp = conn |> api_post("/api/v1/episodes/#{ep.id}/continue") |> json_response(202)
      assert resp["data"]["pipeline"] == "running"
      assert resp["data"]["auto_publish"] == false

      Repo.delete_all(Oban.Job)
      {:ok, _} = Episodes.update_episode(ep, %{pipeline: "failed"})

      resp =
        build_conn()
        |> api_post("/api/v1/episodes/#{ep.id}/continue", %{auto_publish: true})
        |> json_response(202)

      assert %{"auto_publish" => true, "auto_render" => true} = resp["data"]
    end

    test "auto_publish is refused when it cannot work", %{conn: conn, show: show} do
      ep = ep!(%{show_id: show.id, pipeline: "waiting"})

      conn
      |> api_post("/api/v1/episodes/#{ep.id}/continue", %{auto_publish: true})
      |> assert_error(422, "invalid")
    end

    test "rejects unknown fields", %{conn: conn} do
      ep = ep!(%{pipeline: "waiting"})

      conn
      |> api_post("/api/v1/episodes/#{ep.id}/continue", %{nope: true})
      |> assert_error(422, "invalid_request")
    end
  end

  ## Publishing

  describe "POST/DELETE /api/v1/episodes/:id/publish" do
    setup do
      configure_s3()
      stub_storage()
      :ok
    end

    test "publishes the latest version by default, then unpublishes", %{conn: conn, show: show} do
      ep = ep!(%{show_id: show.id, status: "rendered"})
      _v1 = version!(ep, 1)
      v2 = version!(ep, 2)

      resp = conn |> api_post("/api/v1/episodes/#{ep.id}/publish") |> json_response(200)
      pub = resp["data"]["publication"]
      assert pub["published"] == true
      assert pub["version_id"] == v2.id
      assert pub["audio_url"] =~ "https://cdn.example.test/pods/promptly/episodes/ep#{ep.id}/v2-"
      assert pub["feed_url"] =~ "feeds/#{show.slug}.xml"

      resp = build_conn() |> api_delete("/api/v1/episodes/#{ep.id}/publish") |> json_response(200)

      assert resp["data"]["publication"] == %{
               "published" => false,
               "version_id" => nil,
               "feed_url" => nil,
               "audio_url" => nil,
               "published_at" => nil
             }

      build_conn()
      |> api_delete("/api/v1/episodes/#{ep.id}/publish")
      |> assert_error(409, "not_published")
    end

    test "publishes a chosen version", %{conn: conn, show: show} do
      ep = ep!(%{show_id: show.id, status: "rendered"})
      v1 = version!(ep, 1)
      _v2 = version!(ep, 2)

      resp =
        conn
        |> api_post("/api/v1/episodes/#{ep.id}/publish", %{version_id: v1.id})
        |> json_response(200)

      assert resp["data"]["publication"]["version_id"] == v1.id
    end

    test "a one-off goes to the one-offs feed", %{conn: conn} do
      ep = ep!(%{status: "rendered"})
      version!(ep)
      resp = conn |> api_post("/api/v1/episodes/#{ep.id}/publish") |> json_response(200)
      assert resp["data"]["publication"]["feed_url"] =~ "feeds/one-offs.xml"
    end

    test "errors: unknown episode, no versions, bad version", %{conn: conn, show: show} do
      conn |> api_post("/api/v1/episodes/999/publish") |> assert_error(404, "not_found")

      ep = ep!(%{show_id: show.id})

      build_conn()
      |> api_post("/api/v1/episodes/#{ep.id}/publish")
      |> assert_error(409, "not_rendered")

      other = ep!(%{show_id: show.id})
      foreign = version!(other)
      version!(ep)

      build_conn()
      |> api_post("/api/v1/episodes/#{ep.id}/publish", %{version_id: 99_999})
      |> assert_error(404, "version_not_found")

      build_conn()
      |> api_post("/api/v1/episodes/#{ep.id}/publish", %{version_id: foreign.id})
      |> assert_error(404, "version_not_found")

      build_conn()
      |> api_post("/api/v1/episodes/#{ep.id}/publish", %{version_id: "x"})
      |> assert_error(422, "invalid_request")
    end

    test "a private show cannot be published", %{conn: conn} do
      {:ok, private} = Shows.create_show(%{name: "Private", publishable: false})
      ep = ep!(%{show_id: private.id})
      version!(ep)

      conn
      |> api_post("/api/v1/episodes/#{ep.id}/publish")
      |> assert_error(422, "private_show")
    end

    test "a missing file is a 409", %{conn: conn, show: show} do
      ep = ep!(%{show_id: show.id})
      v = version!(ep)
      File.rm!(v.mp3_file)

      conn
      |> api_post("/api/v1/episodes/#{ep.id}/publish")
      |> assert_error(409, "version_file_unavailable")
    end

    test "storage failures are a 502 with a readable message", %{conn: conn, show: show} do
      stub_storage(put: fn _, _, _, _ -> {:error, {:http, 503, "Slow Down"}} end)
      ep = ep!(%{show_id: show.id})
      version!(ep)

      message =
        conn
        |> api_post("/api/v1/episodes/#{ep.id}/publish")
        |> assert_error(502, "storage_error")

      assert message =~ "503"
      assert message =~ "Slow Down"
      assert Promptly.Publishing.status(ep) == :unpublished
    end

    test "S3 not configured", %{conn: conn, show: show} do
      {:ok, _} = Settings.update(%{s3_endpoint: ""})
      ep = ep!(%{show_id: show.id})
      version!(ep)

      conn
      |> api_post("/api/v1/episodes/#{ep.id}/publish")
      |> assert_error(422, "s3_not_configured")
    end

    test "unpublish of an unknown episode", %{conn: conn} do
      conn |> api_delete("/api/v1/episodes/999/publish") |> assert_error(404, "not_found")
    end
  end
end
