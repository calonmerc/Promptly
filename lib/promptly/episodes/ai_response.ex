defmodule Promptly.Episodes.AiResponse do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [:model, :request, :raw_response, :parsed, :episode_id])
  end

  schema "ai_responses" do
    field :model, :string
    field :request, :map, default: %{}
    field :raw_response, :string
    field :parsed, :map, default: %{}
    belongs_to :episode, Promptly.Episodes.Episode

    timestamps(type: :utc_datetime)
  end
end
