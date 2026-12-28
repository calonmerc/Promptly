defmodule Promptly.Library.Clip do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [:name, :kind, :file, :duration_ms, :cues])
  end

  schema "clips" do
    field :name, :string
    field :kind, :string
    field :file, :string
    field :duration_ms, :integer
    field :cues, {:array, :string}, default: []

    timestamps(type: :utc_datetime)
  end
end
