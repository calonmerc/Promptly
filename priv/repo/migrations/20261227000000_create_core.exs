defmodule Promptly.Repo.Migrations.CreateCore do
  use Ecto.Migration

  def change do
    create table(:settings) do
      add :ai_base_url, :string
      add :ai_api_key, :string
      add :ai_model, :string
      add :studio_url, :string
      add :studio_api_key, :string
      add :studio_model, :string
      add :s3_endpoint, :string
      add :s3_region, :string
      add :s3_bucket, :string
      add :s3_access_key, :string
      add :s3_secret_key, :string
      add :s3_public_base_url, :string
      add :s3_prefix, :string
      add :oneoffs_title, :string
      add :oneoffs_description, :string
      add :oneoffs_author, :string
      add :oneoffs_owner_email, :string
      add :oneoffs_category, :string
      add :oneoffs_language, :string
      add :oneoffs_explicit, :boolean, default: false
      add :oneoffs_cover_style, :string
      timestamps(type: :utc_datetime)
    end

    create table(:clips) do
      add :name, :string
      add :kind, :string
      add :file, :string
      add :duration_ms, :integer
      add :cues, {:array, :string}, default: []
      timestamps(type: :utc_datetime)
    end

    create table(:shows) do
      add :name, :string
      add :slug, :string
      add :description, :text
      add :author, :string
      add :owner_email, :string
      add :category, :string
      add :language, :string
      add :explicit, :boolean, default: false
      add :publishable, :boolean, default: false
      add :cover_style, :string
      add :intro_clip_id, references(:clips, on_delete: :nilify_all)
      add :outro_clip_id, references(:clips, on_delete: :nilify_all)
      timestamps(type: :utc_datetime)
    end

    create table(:cast_memory) do
      add :character_name, :string
      add :voice_id, :string
      add :show_id, references(:shows, on_delete: :nilify_all)
      timestamps(type: :utc_datetime)
    end

    create table(:voice_settings) do
      add :voice_id, :string
      add :instructions_enabled, :boolean, default: false
      timestamps(type: :utc_datetime)
    end

    create table(:pronunciations) do
      add :term, :string
      add :spoken, :string
      add :show_id, references(:shows, on_delete: :nilify_all)
      timestamps(type: :utc_datetime)
    end

    create table(:cue_memory) do
      add :cue_name, :string
      add :action, :string
      add :show_id, references(:shows, on_delete: :nilify_all)
      add :clip_id, references(:clips, on_delete: :nilify_all)
      timestamps(type: :utc_datetime)
    end

    create table(:episodes) do
      add :number, :integer
      add :title, :string
      add :summary, :text
      add :show_notes, :text
      add :source_script, :text
      add :status, :string
      add :warnings, {:array, :string}, default: []
      add :one_off, :boolean, default: false
      add :show_id, references(:shows, on_delete: :nilify_all)
      timestamps(type: :utc_datetime)
    end

    create table(:ai_responses) do
      add :model, :string
      add :request, :map, default: %{}
      add :raw_response, :text
      add :parsed, :map, default: %{}
      add :episode_id, references(:episodes, on_delete: :delete_all)
      timestamps(type: :utc_datetime)
    end

    create table(:characters) do
      add :name, :string
      add :description, :text
      add :personality, :string
      add :voice_hint, :string
      add :voice_id, :string
      add :episode_id, references(:episodes, on_delete: :delete_all)
      timestamps(type: :utc_datetime)
    end

    create table(:lines) do
      add :position, :integer
      add :kind, :string
      add :cue_name, :string
      add :source_text, :text
      add :spoken_text, :text
      add :delivery, :text
      add :gap_ms, :integer
      add :episode_id, references(:episodes, on_delete: :delete_all)
      add :character_id, references(:characters, on_delete: :nilify_all)
      add :clip_id, references(:clips, on_delete: :nilify_all)
      timestamps(type: :utc_datetime)
    end

    create table(:recordings) do
      add :file, :string
      add :voice_id, :string
      add :text, :text
      add :delivery, :text
      add :seed, :integer
      add :duration_ms, :integer
      add :line_id, references(:lines, on_delete: :delete_all)
      timestamps(type: :utc_datetime)
    end

    create table(:versions) do
      add :number, :integer
      add :mp3_file, :string
      add :cover_file, :string
      add :duration_ms, :integer
      add :size_bytes, :integer
      add :snapshot, :map, default: %{}
      add :episode_id, references(:episodes, on_delete: :delete_all)
      timestamps(type: :utc_datetime)
    end

    create table(:publications) do
      add :guid, :string
      add :audio_key, :string
      add :cover_key, :string
      add :published_at, :utc_datetime
      add :episode_id, references(:episodes, on_delete: :delete_all)
      add :version_id, references(:versions, on_delete: :restrict)
      timestamps(type: :utc_datetime)
    end

    create unique_index(:shows, [:slug])
    create index(:lines, [:episode_id, :position])
    create unique_index(:recordings, [:line_id])
    create unique_index(:versions, [:episode_id, :number])
    create unique_index(:publications, [:episode_id])
    create unique_index(:voice_settings, [:voice_id])
    create unique_index(:clips, [:name])
  end
end
