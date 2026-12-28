defmodule Promptly.Voices.CastMemory do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [:character_name, :voice_id, :show_id])
  end

  schema "cast_memory" do
    field :character_name, :string
    field :voice_id, :string
    belongs_to :show, Promptly.Shows.Show

    timestamps(type: :utc_datetime)
  end
end
