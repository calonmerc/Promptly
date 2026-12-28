defmodule Promptly.Voices do
  @moduledoc """
  Saved Studio voices, remembered casting and previews.

  Voice ids are the Studio's saved-profile ids. The voice list is cached for a short time
  (`:voices_cache_ttl_ms` app env, default 30 s) in `:persistent_term`; `refresh/0` bypasses it.
  """
  import Ecto.Query

  alias Promptly.{Repo, Settings}
  alias Promptly.Episodes.{Character, Episode, Line}
  alias Promptly.TTS.{Chunker, Client}
  alias Promptly.Voices.{CastMemory, VoiceSetting}

  @cache_key {__MODULE__, :voices}
  @default_ttl 30_000

  ## Voice list

  @doc "Saved voices from the Studio, cached briefly. Errors are not cached."
  def list_voices do
    settings = Settings.get()
    now = System.monotonic_time(:millisecond)

    case :persistent_term.get(@cache_key, nil) do
      {expires, url, voices} when expires > now and url == settings.studio_url -> {:ok, voices}
      _ -> fetch(settings)
    end
  end

  @doc "Drop the cache and fetch the list again."
  def refresh do
    clear_cache()
    fetch(Settings.get())
  end

  def clear_cache, do: :persistent_term.erase(@cache_key) |> then(fn _ -> :ok end)

  defp fetch(settings) do
    with {:ok, voices} <- Client.impl().voices(settings) do
      ttl = Application.get_env(:promptly, :voices_cache_ttl_ms, @default_ttl)
      expires = System.monotonic_time(:millisecond) + ttl
      :persistent_term.put(@cache_key, {expires, settings.studio_url, voices})
      {:ok, voices}
    end
  end

  ## Cast memory

  @doc """
  The remembered voice id for a character name (case-insensitive): the show's pick beats the
  shared one. `show_id` nil looks at the shared pick only.
  """
  def remembered_voice(character_name, show_id) do
    name = normalize(character_name)
    scopes = if show_id, do: [show_id, nil], else: [nil]

    Enum.find_value(scopes, fn scope ->
      case find_memory(name, scope) do
        nil -> nil
        memory -> memory.voice_id
      end
    end)
  end

  @doc "Remember a pick for the show (when there is one) and for the shared list."
  def remember(character_name, show_id, voice_id) do
    name = normalize(character_name)

    Repo.transaction(fn ->
      for scope <- Enum.uniq([show_id, nil]) do
        case upsert_memory(name, character_name, scope, voice_id) do
          {:ok, _} -> :ok
          {:error, changeset} -> Repo.rollback(changeset)
        end
      end

      voice_id
    end)
  end

  defp upsert_memory(name, original, scope, voice_id) do
    case find_memory(name, scope) do
      nil ->
        %CastMemory{}
        |> CastMemory.changeset(%{
          character_name: String.trim(original),
          show_id: scope,
          voice_id: voice_id
        })
        |> Ecto.Changeset.validate_required([:character_name, :voice_id])
        |> Repo.insert()

      memory ->
        memory
        |> CastMemory.changeset(%{voice_id: voice_id})
        |> Ecto.Changeset.validate_required([:voice_id])
        |> Repo.update()
    end
  end

  defp find_memory(name, show_id) do
    query = from m in CastMemory, where: fragment("lower(?)", m.character_name) == ^name, limit: 1

    query =
      if show_id,
        do: where(query, [m], m.show_id == ^show_id),
        else: where(query, [m], is_nil(m.show_id))

    Repo.one(query)
  end

  @doc """
  `%{character_id => voice_id | nil}` for the cast step: a voice already set on the character
  wins, then the remembered pick. Ids that the Studio no longer lists become nil (when the list
  can be fetched).
  """
  def preselect(%Episode{id: id, show_id: show_id}) do
    characters = Repo.all(from c in Character, where: c.episode_id == ^id, order_by: c.id)

    known =
      case list_voices() do
        {:ok, voices} -> MapSet.new(voices, & &1.id)
        _ -> nil
      end

    Map.new(characters, fn c ->
      voice = c.voice_id || remembered_voice(c.name, show_id)
      voice = if voice && known && not MapSet.member?(known, voice), do: nil, else: voice
      {c.id, voice}
    end)
  end

  ## Per-voice settings

  @doc "Whether delivery notes (`instructions`) are sent with this voice. Default true."
  def instructions_enabled?(voice_id) do
    case Repo.get_by(VoiceSetting, voice_id: voice_id) do
      nil -> true
      setting -> setting.instructions_enabled
    end
  end

  def set_instructions_enabled(voice_id, enabled) when is_boolean(enabled) do
    case Repo.get_by(VoiceSetting, voice_id: voice_id) do
      nil -> %VoiceSetting{}
      setting -> setting
    end
    |> VoiceSetting.changeset(%{voice_id: voice_id, instructions_enabled: enabled})
    |> Ecto.Changeset.validate_required([:voice_id])
    |> Repo.insert_or_update()
  end

  ## Previews

  @doc """
  A real spoken line of the character's from the script, for previews: the first speech line of
  30 to 220 characters, else the first speech line that has text. Nil when there is none.
  """
  def sample_line_for(%Character{id: character_id}, %Episode{id: episode_id}) do
    texts =
      Repo.all(
        from l in Line,
          where:
            l.episode_id == ^episode_id and l.character_id == ^character_id and l.kind == "speech",
          order_by: [asc: l.position],
          select: l.spoken_text
      )
      |> Enum.map(&String.trim(&1 || ""))
      |> Enum.reject(&(&1 == ""))

    Enum.find(texts, &(String.length(&1) in 30..220)) || List.first(texts)
  end

  @doc """
  Synthesize `text` with a voice. Returns WAV bytes. A delivery note (`opts[:instructions]`) is
  only sent when instructions are enabled for that voice. Text over 4096 characters is cut to its
  first chunk. Other opts: `:seed`.
  """
  def preview(voice_id, text, opts \\ []) do
    case Chunker.split(text || "") do
      [] ->
        {:error, :empty_text}

      [chunk | _] ->
        instructions = if instructions_enabled?(voice_id), do: opts[:instructions]

        Client.impl().speak(Settings.get(), %{
          voice: voice_id,
          input: chunk,
          instructions: instructions,
          seed: opts[:seed]
        })
    end
  end

  defp normalize(name), do: name |> to_string() |> String.trim() |> String.downcase()
end
