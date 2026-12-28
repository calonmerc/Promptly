defmodule Promptly.Episodes.Episode do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [
      :number,
      :title,
      :summary,
      :show_notes,
      :source_script,
      :status,
      :warnings,
      :one_off,
      :show_id,
      :pipeline,
      :pipeline_note,
      :auto_render,
      :auto_publish,
      :drop_unmatched_cues,
      :author,
      :author_email,
      :explicit,
      :cover_style
    ])
  end

  schema "episodes" do
    field :number, :integer
    field :title, :string
    field :summary, :string
    field :show_notes, :string
    field :source_script, :string
    field :status, :string
    field :warnings, {:array, :string}, default: []
    field :one_off, :boolean, default: false
    # Overrides. nil = inherit from the show, then from the system defaults (Settings).
    field :author, :string
    field :author_email, :string
    field :explicit, :boolean
    field :cover_style, :string
    field :pipeline, :string
    field :pipeline_note, :string
    field :auto_render, :boolean, default: false
    field :auto_publish, :boolean, default: false
    field :drop_unmatched_cues, :boolean, default: false
    belongs_to :show, Promptly.Shows.Show
    has_many :characters, Promptly.Episodes.Character
    has_many :lines, Promptly.Episodes.Line

    timestamps(type: :utc_datetime)
  end
end
