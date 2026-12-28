defmodule Promptly.Repo.Migrations.AddVoiceDescriptionToCharacters do
  use Ecto.Migration

  def change do
    alter table(:characters) do
      # A sound-only description plus four traits that are compared in code.
      add :voice_description, :text
      add :voice_age, :string
      add :voice_pitch, :string
      add :voice_tone, :string
      add :voice_pace, :string
      # true once a person has edited the character; a re-analysis keeps those characters.
      add :edited, :boolean, default: false, null: false

      # Replaced by `voice_description`.
      remove :voice_hint, :string
    end
  end
end
