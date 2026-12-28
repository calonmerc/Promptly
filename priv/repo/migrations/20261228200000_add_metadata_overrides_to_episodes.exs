defmodule Promptly.Repo.Migrations.AddMetadataOverridesToEpisodes do
  use Ecto.Migration

  def change do
    # All nullable: nil means "use the parent's value" (show, then system defaults).
    alter table(:episodes) do
      add :author, :string
      add :author_email, :string
      add :explicit, :boolean
      add :cover_style, :string
    end
  end
end
