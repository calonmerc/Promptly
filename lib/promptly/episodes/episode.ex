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
      :show_id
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
    belongs_to :show, Promptly.Shows.Show
    has_many :characters, Promptly.Episodes.Character
    has_many :lines, Promptly.Episodes.Line

    timestamps(type: :utc_datetime)
  end
end
