defmodule Promptly.TTS.StudioTest do
  use ExUnit.Case, async: false

  alias Promptly.Settings.Setting
  alias Promptly.TTS.Studio

  @stub Promptly.TTS.Studio

  setup do
    Application.put_env(:promptly, :studio_req_options, plug: {Req.Test, @stub})
    on_exit(fn -> Application.delete_env(:promptly, :studio_req_options) end)

    {:ok,
     settings: %Setting{
       studio_url: "http://studio.test:7860/",
       studio_api_key: nil,
       studio_model: "auto"
     }}
  end

  defp read_json(conn) do
    {:ok, body, conn} = Plug.Conn.read_body(conn)
    {Jason.decode!(body), conn}
  end

  describe "voices/1" do
    test "maps saved profiles", %{settings: s} do
      Req.Test.stub(@stub, fn conn ->
        assert conn.request_path == "/tts/voice-profiles"

        Req.Test.json(conn, %{
          "object" => "list",
          "data" => [
            %{
              "id" => "abc123",
              "name" => "Marlowe",
              "description" => "",
              "language" => "English",
              "profile_type" => "design",
              "audio_url" => "/studio/voices/abc123/audio",
              "recipe" => %{"ignored" => true}
            },
            %{"id" => "def456", "name" => "Rue", "description" => nil}
          ]
        })
      end)

      assert {:ok, [first, second]} = Studio.voices(s)

      assert first == %{
               id: "abc123",
               name: "Marlowe",
               description: "",
               language: "English",
               audio_url: "/studio/voices/abc123/audio"
             }

      assert second == %{id: "def456", name: "Rue", description: "", language: "", audio_url: nil}
    end

    test "sends the bearer key only when set", %{settings: s} do
      test = self()

      Req.Test.stub(@stub, fn conn ->
        send(test, {:auth, Plug.Conn.get_req_header(conn, "authorization")})
        Req.Test.json(conn, %{"data" => []})
      end)

      assert {:ok, []} = Studio.voices(s)
      assert_received {:auth, []}

      assert {:ok, []} = Studio.voices(%{s | studio_api_key: "secret"})
      assert_received {:auth, ["Bearer secret"]}
    end

    test "reports an unexpected body and HTTP errors", %{settings: s} do
      Req.Test.stub(@stub, fn conn -> Req.Test.json(conn, %{"nope" => 1}) end)
      assert {:error, :unexpected_response} = Studio.voices(s)

      Req.Test.stub(@stub, fn conn -> Plug.Conn.send_resp(conn, 401, "unauthorized") end)
      assert {:error, {:http, 401, "unauthorized"}} = Studio.voices(s)
    end

    test "needs a Studio URL" do
      assert {:error, :studio_url_not_set} = Studio.voices(%Setting{studio_url: nil})
    end
  end

  describe "speak/2" do
    test "posts the OpenAI-style request and returns the wav bytes", %{settings: s} do
      test = self()

      Req.Test.stub(@stub, fn conn ->
        {body, conn} = read_json(conn)
        send(test, {:request, conn.method, conn.request_path, body})

        conn
        |> Plug.Conn.put_resp_content_type("audio/wav")
        |> Plug.Conn.send_resp(200, "RIFFfakewav")
      end)

      req = %{voice: "abc123", input: "Hello.", instructions: "laughing", seed: 42}
      assert {:ok, "RIFFfakewav"} = Studio.speak(s, req)

      assert_received {:request, "POST", "/v1/audio/speech", body}

      assert body == %{
               "model" => "auto",
               "voice" => "abc123",
               "input" => "Hello.",
               "response_format" => "wav",
               "instructions" => "laughing",
               "seed" => 42
             }
    end

    test "omits blank instructions and a missing seed, truncates long instructions", %{
      settings: s
    } do
      test = self()

      Req.Test.stub(@stub, fn conn ->
        {body, conn} = read_json(conn)
        send(test, {:body, body})
        Plug.Conn.send_resp(conn, 200, "RIFFx")
      end)

      assert {:ok, _} =
               Studio.speak(s, %{voice: "v", input: "Hi.", instructions: "  ", seed: nil})

      assert_received {:body, body}
      refute Map.has_key?(body, "instructions")
      refute Map.has_key?(body, "seed")

      assert {:ok, _} =
               Studio.speak(s, %{
                 voice: "v",
                 input: "Hi.",
                 instructions: String.duplicate("a", 2500)
               })

      assert_received {:body, %{"instructions" => long}}
      assert String.length(long) == 2000
    end

    test "sends the bearer key", %{settings: s} do
      test = self()

      Req.Test.stub(@stub, fn conn ->
        send(test, {:auth, Plug.Conn.get_req_header(conn, "authorization")})
        Plug.Conn.send_resp(conn, 200, "RIFFx")
      end)

      assert {:ok, _} = Studio.speak(%{s | studio_api_key: "k"}, %{voice: "v", input: "Hi."})
      assert_received {:auth, ["Bearer k"]}
    end

    test "rejects input over 4096 characters without calling the Studio", %{settings: s} do
      Req.Test.stub(@stub, fn _conn -> flunk("must not be called") end)

      assert {:error, {:http, 422, msg}} =
               Studio.speak(s, %{voice: "v", input: String.duplicate("a", 4097)})

      assert msg =~ "4096"
      assert {:ok, _} = ok_with(s, String.duplicate("a", 4096))
    end

    defp ok_with(s, input) do
      Req.Test.stub(@stub, fn conn -> Plug.Conn.send_resp(conn, 200, "RIFFx") end)
      Studio.speak(s, %{voice: "v", input: input})
    end

    test "rejects empty input and a missing voice", %{settings: s} do
      assert {:error, {:http, 422, _}} = Studio.speak(s, %{voice: "v", input: " "})
      assert {:error, {:http, 422, _}} = Studio.speak(s, %{voice: nil, input: "Hi."})
    end

    test "429 gives rate_limited with Retry-After seconds", %{settings: s} do
      Req.Test.stub(@stub, fn conn ->
        conn |> Plug.Conn.put_resp_header("retry-after", "12") |> Plug.Conn.send_resp(429, "busy")
      end)

      assert {:error, {:rate_limited, 12}} = Studio.speak(s, %{voice: "v", input: "Hi."})
    end

    test "429 without a usable Retry-After falls back to 5 seconds", %{settings: s} do
      Req.Test.stub(@stub, fn conn -> Plug.Conn.send_resp(conn, 429, "busy") end)
      assert {:error, {:rate_limited, 5}} = Studio.speak(s, %{voice: "v", input: "Hi."})
    end

    test "out-of-memory bodies", %{settings: s} do
      Req.Test.stub(@stub, fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(
          500,
          ~s({"error":{"message":"CUDA out of memory. Tried to allocate 2 GiB"}})
        )
      end)

      assert {:error, {:out_of_memory, "CUDA out of memory. Tried to allocate 2 GiB"}} =
               Studio.speak(s, %{voice: "v", input: "Hi."})

      Req.Test.stub(@stub, fn conn ->
        Plug.Conn.send_resp(conn, 503, "torch.OutOfMemoryError: CUDA error")
      end)

      assert {:error, {:out_of_memory, _}} = Studio.speak(s, %{voice: "v", input: "Hi."})
    end

    test "other errors keep status and body", %{settings: s} do
      Req.Test.stub(@stub, fn conn ->
        conn
        |> Plug.Conn.put_resp_content_type("application/json")
        |> Plug.Conn.send_resp(400, ~s({"error":{"message":"Unknown voice 'x'."}}))
      end)

      assert {:error, {:http, 400, body}} = Studio.speak(s, %{voice: "x", input: "Hi."})
      assert body =~ "Unknown voice"
    end

    test "transport errors", %{settings: s} do
      Req.Test.stub(@stub, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)
      assert {:error, {:transport, _}} = Studio.speak(s, %{voice: "v", input: "Hi."})
    end
  end

  describe "status/1" do
    test "ok when /tts/status answers", %{settings: s} do
      Req.Test.stub(@stub, fn conn ->
        assert conn.request_path == "/tts/status"
        Req.Test.json(conn, %{"state" => "ready"})
      end)

      assert :ok = Studio.status(s)
    end

    test "errors when unreachable or failing", %{settings: s} do
      Req.Test.stub(@stub, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)
      assert {:error, {:transport, _}} = Studio.status(s)

      Req.Test.stub(@stub, fn conn -> Plug.Conn.send_resp(conn, 500, "boom") end)
      assert {:error, {:http, 500, "boom"}} = Studio.status(s)
    end
  end
end
