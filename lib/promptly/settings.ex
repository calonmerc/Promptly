defmodule Promptly.Settings do
  @moduledoc """
  The single settings row: AI endpoint, Studio, S3 and the one-offs feed.

  Secrets (`ai_api_key`, `studio_api_key`, `s3_access_key`, `s3_secret_key`) are stored in the
  database. They are never shown in full: use `mask/1` for display, and `update/1` keeps the
  stored value when a secret is submitted blank.
  """
  alias Promptly.Repo
  alias Promptly.Settings.Setting

  @secrets ~w(ai_api_key studio_api_key s3_access_key s3_secret_key)a

  @defaults %{
    ai_base_url: "https://api.openai.com/v1",
    studio_model: "auto",
    s3_region: "us-east-1",
    s3_prefix: "promptly",
    oneoffs_title: "Promptly One-offs",
    oneoffs_description: "A podcast about anything, on demand.",
    oneoffs_language: "en",
    oneoffs_category: "Technology"
  }

  def secrets, do: @secrets

  @doc "The settings row, created with defaults on first use."
  @spec get() :: Setting.t()
  def get do
    case Repo.one(Setting) do
      nil ->
        defaults =
          Map.put(
            @defaults,
            :studio_url,
            Application.get_env(:promptly, :studio_url, "http://faster-qwen3-tts-studio:7860")
          )

        struct!(Setting, defaults) |> Repo.insert!()

      setting ->
        setting
    end
  end

  def change(%Setting{} = setting \\ get(), attrs \\ %{}), do: Setting.changeset(setting, attrs)

  @doc "Update settings. Blank secret values keep what is stored."
  def update(attrs) do
    attrs = attrs |> Map.new(fn {k, v} -> {to_string(k), v} end)

    attrs =
      Enum.reduce(@secrets, attrs, fn key, acc ->
        if blank?(Map.get(acc, to_string(key))), do: Map.delete(acc, to_string(key)), else: acc
      end)

    get() |> Setting.changeset(attrs) |> Repo.update()
  end

  @doc "Clear one stored secret explicitly."
  def clear_secret(key) when key in @secrets do
    get() |> Ecto.Changeset.change(%{key => nil}) |> Repo.update()
  end

  @doc "`nil` -> `\"not set\"`, otherwise only the last four characters."
  def mask(nil), do: "not set"
  def mask(""), do: "not set"
  def mask(value) when byte_size(value) <= 8, do: "••••"
  def mask(value), do: "••••" <> String.slice(value, -4, 4)

  def ai_configured?(%Setting{} = s), do: present?(s.ai_base_url) and present?(s.ai_model)

  def s3_configured?(%Setting{} = s) do
    Enum.all?(
      [s.s3_endpoint, s.s3_bucket, s.s3_access_key, s.s3_secret_key, s.s3_public_base_url],
      &present?/1
    )
  end

  defp blank?(v), do: v in [nil, ""] or (is_binary(v) and String.trim(v) == "")
  defp present?(v), do: not blank?(v)
end
