defmodule Promptly.Rendering.Version do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [
      :number,
      :mp3_file,
      :cover_file,
      :duration_ms,
      :size_bytes,
      :snapshot,
      :episode_id
    ])
  end

  schema "versions" do
    field :number, :integer
    field :mp3_file, :string
    field :cover_file, :string
    field :duration_ms, :integer
    field :size_bytes, :integer
    field :snapshot, :map, default: %{}
    belongs_to :episode, Promptly.Episodes.Episode

    timestamps(type: :utc_datetime)
  end
end
