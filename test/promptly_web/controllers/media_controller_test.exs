defmodule PromptlyWeb.MediaControllerTest do
  use PromptlyWeb.ConnCase

  alias Promptly.{Paths, Repo, Settings}
  alias Promptly.Library.Clip
  alias Promptly.Rendering.{Recording, Version}

  @bytes Enum.map_join(0..99, &<<&1>>)

  setup do
    File.write!(Path.join(Paths.dir("recordings"), "r-test.wav"), @bytes)
    File.write!(Path.join(Paths.dir("versions"), "v-test.mp3"), @bytes)
    File.write!(Path.join(Paths.dir("versions"), "c-test.jpg"), @bytes)
    File.write!(Path.join(Paths.dir("clips"), "k-test.mp3"), @bytes)
    :ok
  end

  defp insert!(struct), do: Repo.insert!(struct)

  defp recording, do: insert!(%Recording{file: "r-test.wav"})

  test "serves a recording in full with type and accept-ranges", %{conn: conn} do
    r = recording()
    conn = get(conn, "/media/recordings/#{r.id}")
    assert response(conn, 200) == @bytes
    assert get_resp_header(conn, "content-type") == ["audio/wav"]
    assert get_resp_header(conn, "accept-ranges") == ["bytes"]
  end

  test "serves versions, covers and clips with their types", %{conn: conn} do
    v = insert!(%Version{mp3_file: "v-test.mp3", cover_file: "c-test.jpg"})
    c = insert!(%Clip{name: "k", kind: "sfx", file: "k-test.mp3"})

    assert get(conn, "/media/versions/#{v.id}")
           |> then(&{&1.status, get_resp_header(&1, "content-type")}) ==
             {200, ["audio/mpeg"]}

    assert get(conn, "/media/covers/#{v.id}")
           |> then(&{&1.status, get_resp_header(&1, "content-type")}) ==
             {200, ["image/jpeg"]}

    assert get(conn, "/media/clips/#{c.id}")
           |> then(&{&1.status, get_resp_header(&1, "content-type")}) ==
             {200, ["audio/mpeg"]}
  end

  describe "ranges" do
    setup %{conn: conn} do
      %{conn: conn, id: recording().id}
    end

    test "start-end", %{conn: conn, id: id} do
      conn = conn |> put_req_header("range", "bytes=10-19") |> get("/media/recordings/#{id}")
      assert response(conn, 206) == binary_part(@bytes, 10, 10)
      assert get_resp_header(conn, "content-range") == ["bytes 10-19/100"]
    end

    test "open ended", %{conn: conn, id: id} do
      conn = conn |> put_req_header("range", "bytes=90-") |> get("/media/recordings/#{id}")
      assert response(conn, 206) == binary_part(@bytes, 90, 10)
      assert get_resp_header(conn, "content-range") == ["bytes 90-99/100"]
    end

    test "suffix", %{conn: conn, id: id} do
      conn = conn |> put_req_header("range", "bytes=-5") |> get("/media/recordings/#{id}")
      assert response(conn, 206) == binary_part(@bytes, 95, 5)
    end

    test "end past size is clamped", %{conn: conn, id: id} do
      conn = conn |> put_req_header("range", "bytes=95-500") |> get("/media/recordings/#{id}")
      assert response(conn, 206) == binary_part(@bytes, 95, 5)
      assert get_resp_header(conn, "content-range") == ["bytes 95-99/100"]
    end

    test "unsatisfiable", %{conn: conn, id: id} do
      conn = conn |> put_req_header("range", "bytes=100-") |> get("/media/recordings/#{id}")
      assert response(conn, 416)
      assert get_resp_header(conn, "content-range") == ["bytes */100"]
    end
  end

  describe "404s" do
    test "unknown kind, id, non-numeric id, missing file", %{conn: conn} do
      assert get(conn, "/media/nope/1").status == 404
      assert get(conn, "/media/recordings/9999").status == 404
      assert get(conn, "/media/recordings/abc").status == 404
      r = insert!(%Recording{file: "does-not-exist.wav"})
      assert get(conn, "/media/recordings/#{r.id}").status == 404
      nofile = insert!(%Recording{file: nil})
      assert get(conn, "/media/recordings/#{nofile.id}").status == 404
    end

    test "path traversal in the stored name stays inside the folder", %{conn: conn} do
      File.write!(Path.join(Paths.data_dir(), "secret.txt"), "top secret")
      r = insert!(%Recording{file: "../secret.txt"})
      conn = get(conn, "/media/recordings/#{r.id}")
      assert conn.status == 404
    end
  end

  describe "voices" do
    setup do
      {:ok, _} =
        Settings.update(%{"studio_url" => "http://studio.test", "studio_api_key" => "k123"})

      on_exit(fn -> Application.delete_env(:promptly, :media_req_options) end)
      :ok
    end

    test "proxies the Studio sample with the bearer key and supports ranges", %{conn: conn} do
      test_pid = self()

      plug = fn conn ->
        send(
          test_pid,
          {:studio, conn.request_path, Plug.Conn.get_req_header(conn, "authorization")}
        )

        conn
        |> Plug.Conn.put_resp_content_type("audio/wav")
        |> Plug.Conn.send_resp(200, @bytes)
      end

      Application.put_env(:promptly, :media_req_options, plug: plug)

      conn1 = get(conn, "/media/voices/abc123")
      assert response(conn1, 200) == @bytes
      assert hd(get_resp_header(conn1, "content-type")) =~ "audio/wav"
      assert_received {:studio, "/studio/voices/abc123/audio", ["Bearer k123"]}

      conn2 = conn |> put_req_header("range", "bytes=0-9") |> get("/media/voices/abc123")
      assert response(conn2, 206) == binary_part(@bytes, 0, 10)
    end

    test "404 when the Studio does not have it, and for bad ids", %{conn: conn} do
      Application.put_env(:promptly, :media_req_options,
        plug: fn c -> Plug.Conn.send_resp(c, 404, "no") end
      )

      assert get(conn, "/media/voices/zzz").status == 404
      assert get(conn, "/media/voices/a.b").status == 404
    end
  end
end
