defmodule PromptlyWeb.EpisodeComponents do
  @moduledoc """
  Small pieces shared by the episode pages: status badge, step bar, error text and audio helpers.
  """
  use PromptlyWeb, :html

  @steps [
    {:new, "Script"},
    {:details, "Details"},
    {:cast, "Cast"},
    {:review, "Review"},
    {:render, "Render"},
    {:publish, "Publish"}
  ]

  attr :status, :string, required: true

  def status_badge(assigns) do
    ~H"""
    <span class={["badge badge-sm", badge_class(@status)]} data-status={@status}>
      {label(@status)}
    </span>
    """
  end

  defp badge_class("draft"), do: "badge-ghost"
  defp badge_class("analyzed"), do: "badge-info"
  defp badge_class("cast"), do: "badge-secondary"
  defp badge_class("reviewed"), do: "badge-warning"
  defp badge_class("rendered"), do: "badge-success"
  defp badge_class(_), do: "badge-ghost"

  def label("draft"), do: "Draft"
  def label("analyzed"), do: "Analyzed"
  def label("cast"), do: "Cast"
  def label("reviewed"), do: "Reviewed"
  def label("rendered"), do: "Rendered"
  def label(other), do: to_string(other)

  @doc "The page a person should visit next for an episode in this status, with a button label."
  def next_step(%{id: id, status: status}) do
    case status do
      "analyzed" -> {"Cast", ~p"/episodes/#{id}/cast"}
      "cast" -> {"Review", ~p"/episodes/#{id}/review"}
      "reviewed" -> {"Render", ~p"/episodes/#{id}/render"}
      "rendered" -> {"Publish", ~p"/episodes/#{id}/publish"}
      _ -> nil
    end
  end

  attr :episode, :map, required: true
  attr :current, :atom, required: true, values: [:details, :cast, :review, :render, :publish]

  @doc "Step bar for an existing episode. Steps are links so people can go back."
  def steps(assigns) do
    assigns = assign(assigns, :steps, Enum.reject(@steps, &(elem(&1, 0) == :new)))

    ~H"""
    <nav id="episode-steps" aria-label="Episode steps" class="flex flex-wrap items-center gap-1">
      <.link
        :for={{key, text} <- @steps}
        id={"step-#{key}"}
        navigate={step_path(@episode, key)}
        aria-current={if @current == key, do: "step"}
        class={[
          "rounded-lg px-3 py-1.5 text-sm font-medium hover:bg-base-200",
          @current == key && "bg-primary/15 text-primary"
        ]}
      >
        {text}
      </.link>
    </nav>
    """
  end

  defp step_path(%{id: id}, :details), do: ~p"/episodes/#{id}"
  defp step_path(%{id: id}, :cast), do: ~p"/episodes/#{id}/cast"
  defp step_path(%{id: id}, :review), do: ~p"/episodes/#{id}/review"
  defp step_path(%{id: id}, :render), do: ~p"/episodes/#{id}/render"
  defp step_path(%{id: id}, :publish), do: ~p"/episodes/#{id}/publish"

  @doc "A name for an episode: `Show #3: Title`, or just the title."
  def episode_name(episode) do
    title = if blank?(episode.title), do: "Untitled episode", else: episode.title

    case {episode.show, episode.number} do
      {%{name: name}, n} when is_integer(n) -> "#{name} #{n}: #{title}"
      {%{name: name}, _} -> "#{name}: #{title}"
      _ -> title
    end
  end

  def blank?(nil), do: true
  def blank?(text), do: String.trim(to_string(text)) == ""

  @doc "Plain text for an error returned by a context, AI client or Studio client."
  def format_error(:ai_not_configured), do: "The AI endpoint is not set up yet."
  def format_error(:empty_script), do: "Paste a script first."
  def format_error(:empty_text), do: "There is no text to speak."

  def format_error({:invalid_response, errors}),
    do: "The AI kept returning an invalid answer: " <> Enum.join(List.wrap(errors), "; ")

  def format_error(:truncated),
    do: "The AI reply was cut off and the script could not be split any further."

  def format_error({:http, status, body}) when is_binary(body),
    do: "HTTP #{status}" <> if(body == "", do: "", else: ": " <> String.slice(body, 0, 300))

  def format_error({:http, status, body}), do: "HTTP #{status}: " <> inspect(body)
  def format_error({:transport, reason}), do: "Could not connect: " <> format_error(reason)
  def format_error({:rate_limited, secs}), do: "The Studio is busy. Try again in #{secs} s."
  def format_error({:out_of_memory, msg}), do: "The Studio ran out of memory: " <> msg
  def format_error(%Ecto.Changeset{} = cs), do: "Could not save: " <> changeset_errors(cs)
  def format_error(reason) when is_binary(reason), do: reason
  def format_error(%{__exception__: true} = e), do: Exception.message(e)
  def format_error(reason), do: inspect(reason)

  defp changeset_errors(cs) do
    cs
    |> Ecto.Changeset.traverse_errors(fn {msg, _} -> msg end)
    |> Enum.map_join("; ", fn {field, msgs} -> "#{field} #{Enum.join(msgs, ", ")}" end)
  end

  @doc "A `data:` URI for WAV bytes, small enough for previews."
  def wav_data_uri(bytes) when is_binary(bytes),
    do: "data:audio/wav;base64," <> Base.encode64(bytes)

  @doc "Parse an integer from form input; nil when blank or invalid."
  def parse_int(value) when is_integer(value), do: value

  def parse_int(value) when is_binary(value) do
    case Integer.parse(String.trim(value)) do
      {int, ""} -> int
      _ -> nil
    end
  end

  def parse_int(_), do: nil

  attr :message, :string, default: nil
  attr :id, :string, required: true
  slot :inner_block

  def error_box(assigns) do
    ~H"""
    <div :if={@message || @inner_block != []} id={@id} role="alert" class="alert alert-error">
      <.icon name="hero-exclamation-circle" class="size-5 shrink-0" />
      <div>
        {@message}
        {render_slot(@inner_block)}
      </div>
    </div>
    """
  end
end
