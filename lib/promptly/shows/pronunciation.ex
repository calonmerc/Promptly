defmodule Promptly.Shows.Pronunciation do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [:term, :spoken, :show_id])
  end

  schema "pronunciations" do
    field :term, :string
    field :spoken, :string
    belongs_to :show, Promptly.Shows.Show

    timestamps(type: :utc_datetime)
  end
end
