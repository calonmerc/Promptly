defmodule Promptly.Episodes.Character do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  alias Promptly.Analysis.VoiceDescriptions

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [
      :name,
      :description,
      :personality,
      :voice_description,
      :voice_age,
      :voice_pitch,
      :voice_tone,
      :voice_pace,
      :voice_id,
      :edited,
      :episode_id
    ])
    |> normalize_traits()
    |> validate_length(:voice_description, max: VoiceDescriptions.max_description())
  end

  # A blank trait is nil; anything else must be one of the allowed values.
  defp normalize_traits(changeset) do
    Enum.reduce(VoiceDescriptions.traits(), changeset, fn {trait, allowed}, cs ->
      field = VoiceDescriptions.field(trait)

      case fetch_change(cs, field) do
        {:ok, value} when is_binary(value) ->
          value = value |> String.trim() |> String.downcase()

          cond do
            value == "" -> put_change(cs, field, nil)
            value in allowed -> put_change(cs, field, value)
            true -> add_error(cs, field, "must be one of: " <> Enum.join(allowed, ", "))
          end

        _ ->
          cs
      end
    end)
  end

  schema "characters" do
    field :name, :string
    field :description, :string
    field :personality, :string
    field :voice_description, :string
    field :voice_age, :string
    field :voice_pitch, :string
    field :voice_tone, :string
    field :voice_pace, :string
    field :voice_id, :string
    field :edited, :boolean, default: false
    belongs_to :episode, Promptly.Episodes.Episode

    timestamps(type: :utc_datetime)
  end
end
