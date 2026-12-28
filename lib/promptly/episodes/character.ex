defmodule Promptly.Episodes.Character do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [:name, :description, :personality, :voice_hint, :voice_id, :episode_id])
  end

  schema "characters" do
    field :name, :string
    field :description, :string
    field :personality, :string
    field :voice_hint, :string
    field :voice_id, :string
    belongs_to :episode, Promptly.Episodes.Episode

    timestamps(type: :utc_datetime)
  end
end
