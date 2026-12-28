defmodule Promptly.Voices.VoiceSetting do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [:voice_id, :instructions_enabled])
  end

  schema "voice_settings" do
    field :voice_id, :string
    field :instructions_enabled, :boolean, default: false

    timestamps(type: :utc_datetime)
  end
end
