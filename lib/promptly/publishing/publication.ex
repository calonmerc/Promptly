defmodule Promptly.Publishing.Publication do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [:guid, :audio_key, :cover_key, :published_at, :episode_id, :version_id])
  end

  schema "publications" do
    field :guid, :string
    field :audio_key, :string
    field :cover_key, :string
    field :published_at, :utc_datetime
    belongs_to :episode, Promptly.Episodes.Episode
    belongs_to :version, Promptly.Rendering.Version

    timestamps(type: :utc_datetime)
  end
end
