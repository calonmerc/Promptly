defmodule Promptly.Rendering.Recording do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [:file, :voice_id, :text, :delivery, :seed, :duration_ms, :line_id])
  end

  schema "recordings" do
    field :file, :string
    field :voice_id, :string
    field :text, :string
    field :delivery, :string
    field :seed, :integer
    field :duration_ms, :integer
    belongs_to :line, Promptly.Episodes.Line

    timestamps(type: :utc_datetime)
  end
end
