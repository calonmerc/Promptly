defmodule Promptly.Repo.Migrations.AddPipelineToEpisodes do
  use Ecto.Migration

  def change do
    alter table(:episodes) do
      # nil = driven by hand in the UI; otherwise "running" | "waiting" | "failed" | "done"
      add :pipeline, :string
      add :pipeline_note, :text
      add :auto_render, :boolean, default: false, null: false
      add :auto_publish, :boolean, default: false, null: false
      add :drop_unmatched_cues, :boolean, default: false, null: false
    end
  end
end
