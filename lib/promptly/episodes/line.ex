defmodule Promptly.Episodes.Line do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [
      :position,
      :kind,
      :cue_name,
      :source_text,
      :spoken_text,
      :delivery,
      :gap_ms,
      :episode_id,
      :character_id,
      :clip_id
    ])
  end

  schema "lines" do
    field :position, :integer
    field :kind, :string
    field :cue_name, :string
    field :source_text, :string
    field :spoken_text, :string
    field :delivery, :string
    field :gap_ms, :integer
    belongs_to :episode, Promptly.Episodes.Episode
    belongs_to :character, Promptly.Episodes.Character
    belongs_to :clip, Promptly.Library.Clip

    timestamps(type: :utc_datetime)
  end
end
