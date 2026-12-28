defmodule Promptly.Library.CueMemory do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [:cue_name, :action, :show_id, :clip_id])
  end

  schema "cue_memory" do
    field :cue_name, :string
    field :action, :string
    belongs_to :show, Promptly.Shows.Show
    belongs_to :clip, Promptly.Library.Clip

    timestamps(type: :utc_datetime)
  end
end
