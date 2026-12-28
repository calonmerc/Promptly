defmodule Promptly.Settings.Setting do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [
      :ai_base_url,
      :ai_api_key,
      :ai_model,
      :studio_url,
      :studio_api_key,
      :studio_model,
      :s3_endpoint,
      :s3_region,
      :s3_bucket,
      :s3_access_key,
      :s3_secret_key,
      :s3_public_base_url,
      :s3_prefix,
      :oneoffs_title,
      :oneoffs_description,
      :oneoffs_author,
      :oneoffs_owner_email,
      :oneoffs_category,
      :oneoffs_language,
      :oneoffs_explicit,
      :oneoffs_cover_style
    ])
  end

  schema "settings" do
    field :ai_base_url, :string
    field :ai_api_key, :string
    field :ai_model, :string
    field :studio_url, :string
    field :studio_api_key, :string
    field :studio_model, :string
    field :s3_endpoint, :string
    field :s3_region, :string
    field :s3_bucket, :string
    field :s3_access_key, :string
    field :s3_secret_key, :string
    field :s3_public_base_url, :string
    field :s3_prefix, :string
    field :oneoffs_title, :string
    field :oneoffs_description, :string
    field :oneoffs_author, :string
    field :oneoffs_owner_email, :string
    field :oneoffs_category, :string
    field :oneoffs_language, :string
    field :oneoffs_explicit, :boolean, default: false
    field :oneoffs_cover_style, :string

    timestamps(type: :utc_datetime)
  end
end
