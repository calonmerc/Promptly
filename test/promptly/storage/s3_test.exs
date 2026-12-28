defmodule Promptly.Storage.S3Test do
  use ExUnit.Case, async: false

  alias Promptly.Settings.Setting
  alias Promptly.Storage.S3

  @settings %Setting{
    s3_endpoint: "https://s3.example.test",
    s3_region: "eu-west-2",
    s3_bucket: "pods",
    s3_access_key: "AKIDEXAMPLE",
    s3_secret_key: "secret",
    s3_public_base_url: "https://cdn.example.test/pods/",
    s3_prefix: "/promptly/"
  }

  setup do
    Application.put_env(:promptly, :s3_req_options, plug: {Req.Test, S3}, retry: false)
    on_exit(fn -> Application.delete_env(:promptly, :s3_req_options) end)
    :ok
  end

  defp header(conn, name), do: conn |> Plug.Conn.get_req_header(name) |> List.first()

  test "put signs a path-style request with the content type and applies the prefix" do
    test = self()

    Req.Test.stub(S3, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)
      send(test, {:req, conn, body})
      Plug.Conn.send_resp(conn, 200, "")
    end)

    assert :ok = S3.put(@settings, "feeds/a.xml", {:binary, "<rss/>"}, "application/rss+xml")

    assert_received {:req, conn, body}
    assert conn.method == "PUT"
    assert conn.host == "s3.example.test"
    assert conn.request_path == "/pods/promptly/feeds/a.xml"
    assert body == "<rss/>"
    assert header(conn, "content-type") == "application/rss+xml"
    assert header(conn, "content-length") == "6"

    assert header(conn, "x-amz-content-sha256") ==
             Base.encode16(:crypto.hash(:sha256, "<rss/>"), case: :lower)

    assert header(conn, "x-amz-date") =~ ~r/^\d{8}T\d{6}Z$/
    refute header(conn, "x-amz-acl")

    auth = header(conn, "authorization")
    assert auth =~ "AWS4-HMAC-SHA256 Credential=AKIDEXAMPLE/"
    assert auth =~ "/eu-west-2/s3/aws4_request"

    assert auth =~
             "SignedHeaders=content-length;content-type;host;x-amz-content-sha256;x-amz-date"

    assert auth =~ ~r/Signature=[0-9a-f]{64}/
  end

  test "put reads a small file; a large file is streamed unsigned with content-length" do
    test = self()

    Req.Test.stub(S3, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn, length: 20_000_000)
      send(test, {:req, conn, byte_size(body)})
      Plug.Conn.send_resp(conn, 200, "")
    end)

    dir = Path.join(System.tmp_dir!(), "s3test-#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)

    small = Path.join(dir, "small.mp3")
    File.write!(small, :binary.copy("a", 1000))
    assert :ok = S3.put(@settings, "a.mp3", {:file, small}, "audio/mpeg")
    assert_received {:req, conn, 1000}
    assert header(conn, "x-amz-content-sha256") != "UNSIGNED-PAYLOAD"

    big = Path.join(dir, "big.mp3")
    File.write!(big, :binary.copy("b", 9 * 1024 * 1024))
    assert :ok = S3.put(@settings, "b.mp3", {:file, big}, "audio/mpeg")
    assert_received {:req, conn, size}
    assert size == 9 * 1024 * 1024
    assert header(conn, "x-amz-content-sha256") == "UNSIGNED-PAYLOAD"
    assert header(conn, "content-length") == to_string(9 * 1024 * 1024)
    assert header(conn, "content-type") == "audio/mpeg"
  end

  test "put reports missing files, bad keys, http errors and missing config" do
    Req.Test.stub(S3, fn conn -> Plug.Conn.send_resp(conn, 403, "<Error>AccessDenied</Error>") end)

    assert {:error, {:file, :enoent}} = S3.put(@settings, "a", {:file, "/nonexistent"}, "x/y")
    assert {:error, {:invalid_key, "a b"}} = S3.put(@settings, "a b", {:binary, "x"}, "x/y")
    assert {:error, {:invalid_key, _}} = S3.put(@settings, "../x", {:binary, "x"}, "x/y")

    assert {:error, {:http, 403, "<Error>AccessDenied</Error>"}} =
             S3.put(@settings, "a", {:binary, "x"}, "x/y")

    assert {:error, :s3_not_configured} = S3.put(%Setting{}, "a", {:binary, "x"}, "x/y")
  end

  test "endpoint without scheme defaults to https and keeps a port" do
    test = self()

    Req.Test.stub(S3, fn conn ->
      send(test, {:conn, conn})
      Plug.Conn.send_resp(conn, 204, "")
    end)

    s = %{@settings | s3_endpoint: "minio.local:9000/", s3_prefix: nil}
    assert :ok = S3.delete(s, "k.mp3")
    assert_received {:conn, conn}
    assert conn.method == "DELETE"
    assert conn.scheme == :https
    assert conn.port == 9000
    assert conn.request_path == "/pods/k.mp3"
  end

  test "delete treats 404 as success, other errors as errors" do
    Req.Test.stub(S3, fn conn -> Plug.Conn.send_resp(conn, 404, "") end)
    assert :ok = S3.delete(@settings, "gone")
    Req.Test.stub(S3, fn conn -> Plug.Conn.send_resp(conn, 500, "boom") end)
    assert {:error, {:http, 500, "boom"}} = S3.delete(@settings, "x")
  end

  test "head returns size or not_found" do
    Req.Test.stub(S3, fn conn ->
      assert conn.method == "HEAD"
      conn |> Plug.Conn.put_resp_header("content-length", "1234") |> Plug.Conn.send_resp(200, "")
    end)

    assert {:ok, %{size: 1234}} = S3.head(@settings, "x.mp3")

    Req.Test.stub(S3, fn conn -> Plug.Conn.send_resp(conn, 404, "") end)
    assert {:error, :not_found} = S3.head(@settings, "x.mp3")
  end

  test "public_url handles slashes and the prefix" do
    assert S3.public_url(@settings, "feeds/a.xml") ==
             "https://cdn.example.test/pods/promptly/feeds/a.xml"

    assert S3.public_url(%{@settings | s3_prefix: ""}, "/a.xml") ==
             "https://cdn.example.test/pods/a.xml"

    assert S3.public_url(%{@settings | s3_prefix: nil, s3_public_base_url: "https://x.test"}, "a") ==
             "https://x.test/a"
  end
end
