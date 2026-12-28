defmodule Promptly.Shows.Show do
  use Ecto.Schema

  @moduledoc false

  import Ecto.Changeset

  @type t :: %__MODULE__{}

  @doc false
  def changeset(struct, attrs) do
    struct
    |> cast(attrs, [
      :name,
      :slug,
      :description,
      :author,
      :owner_email,
      :category,
      :language,
      :explicit,
      :publishable,
      :cover_style,
      :intro_clip_id,
      :outro_clip_id
    ])
  end

  schema "shows" do
    field :name, :string
    field :slug, :string
    field :description, :string
    field :author, :string
    field :owner_email, :string
    field :category, :string
    field :language, :string
    field :explicit, :boolean, default: false
    field :publishable, :boolean, default: false
    field :cover_style, :string
    belongs_to :intro_clip, Promptly.Library.Clip
    belongs_to :outro_clip, Promptly.Library.Clip

    timestamps(type: :utc_datetime)
  end
end
