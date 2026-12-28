defmodule Promptly.AI.OpenAITest do
  use ExUnit.Case, async: false

  alias Promptly.AI.OpenAI
  alias Promptly.Settings.Setting

  @settings %Setting{
    ai_base_url: "http://ai.test/v1/",
    ai_api_key: "sk-test-secret",
    ai_model: "test-model"
  }

  setup do
    Application.put_env(:promptly, :ai_req_options, plug: {Req.Test, OpenAI}, retry: false)
    on_exit(fn -> Application.delete_env(:promptly, :ai_req_options) end)
    :ok
  end

  defp stub_chat(reply, status \\ 200) do
    test = self()

    Req.Test.stub(OpenAI, fn conn ->
      {:ok, body, conn} = Plug.Conn.read_body(conn)

      send(
        test,
        {:request, conn.method, conn.request_path, conn.req_headers,
         if(body == "", do: nil, else: Jason.decode!(body))}
      )

      conn
      |> Plug.Conn.put_resp_content_type("application/json")
      |> Plug.Conn.send_resp(status, Jason.encode!(reply))
    end)
  end

  defp completion(content, finish \\ "stop") do
    %{
      "choices" => [
        %{"message" => %{"role" => "assistant", "content" => content}, "finish_reason" => finish}
      ]
    }
  end

  @msgs [%{role: "user", content: "hi"}]

  describe "chat/3" do
    test "json_schema request shape, bearer key, trailing slash in base url" do
      stub_chat(completion(~s({"a":1})))
      schema = %{"type" => "object"}

      assert {:ok, %{content: ~s({"a":1}), finish_reason: "stop", raw: raw}} =
               OpenAI.chat(@settings, @msgs,
                 format: :json_schema,
                 schema: schema,
                 schema_name: "thing"
               )

      assert is_binary(raw) and raw =~ "choices"

      assert_received {:request, "POST", "/v1/chat/completions", headers, body}
      assert {"authorization", "Bearer sk-test-secret"} in headers

      assert body == %{
               "model" => "test-model",
               "messages" => [%{"role" => "user", "content" => "hi"}],
               "response_format" => %{
                 "type" => "json_schema",
                 "json_schema" => %{"name" => "thing", "strict" => true, "schema" => schema}
               }
             }
    end

    test "json_object and text formats" do
      stub_chat(completion("ok"))
      assert {:ok, _} = OpenAI.chat(@settings, @msgs, format: :json_object)
      assert_received {:request, _, _, _, %{"response_format" => %{"type" => "json_object"}}}

      assert {:ok, _} = OpenAI.chat(@settings, @msgs, format: :text)
      assert_received {:request, _, _, _, body}
      refute Map.has_key?(body, "response_format")
    end

    test "json_schema without a schema is an error and sends nothing" do
      assert {:error, :missing_schema} = OpenAI.chat(@settings, @msgs, format: :json_schema)
      refute_received {:request, _, _, _, _}
    end

    test "no Authorization header without a key" do
      stub_chat(completion("ok"))
      assert {:ok, _} = OpenAI.chat(%{@settings | ai_api_key: nil}, @msgs, format: :text)
      assert_received {:request, _, _, headers, _}
      refute Enum.any?(headers, fn {k, _} -> k == "authorization" end)
    end

    test "reports finish_reason length so callers can detect truncation" do
      stub_chat(completion("{\"title\": \"cut", "length"))
      assert {:ok, %{finish_reason: "length"}} = OpenAI.chat(@settings, @msgs, format: :text)
    end

    test "content given as text parts is joined" do
      stub_chat(
        completion([%{"type" => "text", "text" => "ab"}, %{"type" => "text", "text" => "cd"}])
      )

      assert {:ok, %{content: "abcd"}} = OpenAI.chat(@settings, @msgs, format: :text)
    end

    test "refusal and empty replies" do
      stub_chat(%{
        "choices" => [
          %{"message" => %{"content" => nil, "refusal" => "no"}, "finish_reason" => "stop"}
        ]
      })

      assert {:error, {:refusal, "no"}} = OpenAI.chat(@settings, @msgs, format: :text)

      stub_chat(completion(nil))
      assert {:error, :empty_response} = OpenAI.chat(@settings, @msgs, format: :text)

      stub_chat(%{"unexpected" => true})
      assert {:error, :bad_response} = OpenAI.chat(@settings, @msgs, format: :text)
    end

    test "HTTP errors carry the status and API message, never the key" do
      stub_chat(%{"error" => %{"message" => "Invalid API key"}}, 401)

      assert {:error, {:http, 401, "Invalid API key"} = err} =
               OpenAI.chat(@settings, @msgs, format: :text)

      refute inspect(err) =~ "sk-test-secret"
    end

    test "transport errors" do
      Req.Test.stub(OpenAI, fn conn -> Req.Test.transport_error(conn, :econnrefused) end)
      assert {:error, {:transport, :econnrefused}} = OpenAI.chat(@settings, @msgs, format: :text)
    end

    test "missing base url" do
      assert {:error, :no_base_url} =
               OpenAI.chat(%{@settings | ai_base_url: ""}, @msgs, format: :text)
    end
  end

  describe "models/1" do
    test "GET /models returns sorted unique ids" do
      stub_chat(%{"object" => "list", "data" => [%{"id" => "b"}, %{"id" => "a"}, %{"id" => "b"}]})
      assert {:ok, ["a", "b"]} = OpenAI.models(@settings)
      assert_received {:request, "GET", "/v1/models", headers, _}
      assert {"authorization", "Bearer sk-test-secret"} in headers
    end

    test "errors" do
      stub_chat(%{"error" => %{"message" => "nope"}}, 403)
      assert {:error, {:http, 403, "nope"}} = OpenAI.models(@settings)

      stub_chat(%{"weird" => 1})
      assert {:error, :bad_response} = OpenAI.models(@settings)
    end
  end
end
