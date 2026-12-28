defmodule PromptlyWeb.SettingsLive do
  use PromptlyWeb, :live_view

  import PromptlyWeb.ShowComponents,
    only: [category_options: 0, cover_style_options: 0, cover_preview: 1, data_url: 1]

  alias Promptly.Rendering.Cover
  alias Promptly.Settings

  @secret_labels %{
    ai_api_key: "API key",
    studio_api_key: "API key (optional)",
    s3_access_key: "Access key",
    s3_secret_key: "Secret key"
  }

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Settings")
     |> assign(models: [], results: %{}, busy: MapSet.new())
     |> assign(preview_src: nil, preview_error: nil, preview_ref: nil, preview_key: nil)
     |> load_setting()
     |> initial_preview()}
  end

  defp load_setting(socket) do
    setting = Settings.get()
    assign(socket, setting: setting, form: to_form(Settings.change(setting), as: :setting))
  end

  @impl true
  def handle_event("validate", %{"setting" => params}, socket) do
    {:noreply,
     socket
     |> assign(form: to_form(Settings.change(socket.assigns.setting, params), as: :setting))
     |> request_preview()}
  end

  def handle_event("save", %{"setting" => params}, socket) do
    case Settings.update(params) do
      {:ok, _} ->
        {:noreply, socket |> put_flash(:info, "Settings saved.") |> load_setting()}

      {:error, changeset} ->
        {:noreply,
         socket
         |> put_flash(:error, "Could not save settings.")
         |> assign(form: to_form(changeset, as: :setting))}
    end
  end

  def handle_event("clear_secret", %{"key" => key}, socket) do
    case Enum.find(Settings.secrets(), &(Atom.to_string(&1) == key)) do
      nil ->
        {:noreply, socket}

      secret ->
        {:ok, _} = Settings.clear_secret(secret)

        {:noreply,
         socket |> put_flash(:info, "#{@secret_labels[secret]} cleared.") |> load_setting()}
    end
  end

  def handle_event("load_models", _params, socket) do
    {:noreply, run(socket, :models, &load_models/1)}
  end

  def handle_event("test_ai", _params, socket), do: {:noreply, run(socket, :ai, &test_ai/1)}

  def handle_event("test_studio", _params, socket),
    do: {:noreply, run(socket, :studio, &test_studio/1)}

  def handle_event("test_s3", _params, socket), do: {:noreply, run(socket, :s3, &test_s3/1)}

  # Rendered by the LiveView process right after mount (not as an async task), so the page shows
  # first and the connection tests above are never waiting on the preview.
  defp initial_preview(socket) do
    if connected?(socket), do: send(self(), :initial_preview)
    socket
  end

  @impl true
  def handle_info(:initial_preview, socket) do
    changeset = socket.assigns.form.source
    style = Ecto.Changeset.get_field(changeset, :oneoffs_cover_style)
    title = Ecto.Changeset.get_field(changeset, :oneoffs_title)
    label = if title in [nil, ""], do: "Promptly One-offs", else: title

    socket =
      case Cover.preview(style, label, "Episode title") do
        {:ok, jpeg} ->
          assign(socket, preview_src: data_url(jpeg), preview_key: {style, title})

        {:error, message} ->
          assign(socket, preview_error: message, preview_key: {style, title})
      end

    {:noreply, socket}
  end

  # The one-offs cover preview follows the form (style and title).
  defp request_preview(socket) do
    changeset = socket.assigns.form.source
    style = Ecto.Changeset.get_field(changeset, :oneoffs_cover_style)
    title = Ecto.Changeset.get_field(changeset, :oneoffs_title)
    key = {style, title}

    if not connected?(socket) or key == socket.assigns.preview_key do
      socket
    else
      ref = make_ref()
      label = if title in [nil, ""], do: "Promptly One-offs", else: title

      socket
      |> assign(preview_key: key, preview_ref: ref)
      |> start_async(:preview, fn -> {ref, Cover.preview(style, label, "Episode title")} end)
    end
  end

  @impl true
  def handle_async(:preview, {:ok, {ref, result}}, socket) do
    cond do
      ref != socket.assigns.preview_ref ->
        {:noreply, socket}

      match?({:ok, _}, result) ->
        {:ok, jpeg} = result
        {:noreply, assign(socket, preview_src: data_url(jpeg), preview_error: nil)}

      true ->
        {:error, message} = result
        {:noreply, assign(socket, preview_src: nil, preview_error: message)}
    end
  end

  def handle_async(:preview, {:exit, _reason}, socket),
    do: {:noreply, assign(socket, preview_src: nil, preview_error: "Preview failed.")}

  def handle_async({:test, name}, {:ok, result}, socket),
    do: {:noreply, finish(socket, name, result)}

  def handle_async({:test, name}, {:exit, reason}, socket),
    do: {:noreply, finish(socket, name, {:error, "Crashed: " <> inspect(reason)})}

  defp run(socket, name, fun) do
    setting = socket.assigns.setting

    socket
    |> assign(busy: MapSet.put(socket.assigns.busy, name))
    |> assign(results: Map.delete(socket.assigns.results, name))
    |> start_async({:test, name}, fn -> fun.(setting) end)
  end

  defp finish(socket, name, result) do
    socket =
      case {name, result} do
        {:models, {:ok, _msg, models}} -> assign(socket, models: models)
        _ -> socket
      end

    result =
      case result do
        {:ok, msg, _} -> {:ok, msg}
        other -> other
      end

    assign(socket,
      busy: MapSet.delete(socket.assigns.busy, name),
      results: Map.put(socket.assigns.results, name, result)
    )
  end

  # Connection tests run against the saved settings.

  defp load_models(setting) do
    case Promptly.AI.Client.impl().models(setting) do
      {:ok, models} -> {:ok, "#{length(models)} models loaded.", models}
      {:error, reason} -> {:error, format_error(reason)}
    end
  end

  defp test_ai(setting) do
    case Promptly.AI.Client.impl().models(setting) do
      {:ok, models} -> {:ok, "Connected. #{length(models)} models available.", models}
      {:error, reason} -> {:error, format_error(reason)}
    end
  end

  defp test_studio(setting) do
    tts = Promptly.TTS.Client.impl()

    with :ok <- wrap(tts.status(setting), "Studio status check failed"),
         {:ok, voices} <- wrap(tts.voices(setting), "Studio reachable, but listing voices failed") do
      {:ok, "Connected. #{length(voices)} saved voices.", voices}
    end
  end

  defp test_s3(setting) do
    storage = Promptly.Storage.ObjectStorage.impl()
    key = "connection-test.txt"

    result =
      with :ok <-
             wrap(
               storage.put(setting, key, {:binary, "promptly connection test"}, "text/plain"),
               "Upload failed"
             ),
           {:ok, _} <- wrap(storage.head(setting, key), "Upload worked, but HEAD failed") do
        :ok
      end

    # Always try to remove the test object, even when HEAD failed.
    deleted = storage.delete(setting, key)

    case {result, deleted} do
      {:ok, :ok} ->
        {:ok, "Upload, HEAD and delete of #{key} all worked.", nil}

      {:ok, {:error, reason}} ->
        {:error, "Upload and HEAD worked, but delete failed: " <> format_error(reason)}

      {{:error, msg}, _} ->
        {:error, msg}
    end
  end

  defp wrap(:ok, _), do: :ok
  defp wrap({:ok, _} = ok, _), do: ok
  defp wrap({:error, reason}, prefix), do: {:error, "#{prefix}: #{format_error(reason)}"}

  defp format_error(reason) when is_binary(reason), do: reason
  defp format_error(%{__exception__: true} = e), do: Exception.message(e)

  defp format_error({:http, status, body}),
    do: "HTTP #{status}: #{String.slice(to_string(body), 0, 300)}"

  defp format_error({:transport, reason}), do: "Could not connect: " <> format_error(reason)
  defp format_error(reason), do: inspect(reason)

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :secret_labels, @secret_labels)

    ~H"""
    <Layouts.app flash={@flash} active={:settings}>
      <.header>
        Settings
        <:subtitle>
          Connection tests and “Load models” use the <strong>saved</strong> settings, so save first.
        </:subtitle>
      </.header>

      <.form for={@form} id="settings-form" phx-change="validate" phx-submit="save" class="space-y-6">
        <.section title="AI endpoint" icon="hero-sparkles" id="section-ai">
          <p class="text-sm opacity-70">Any OpenAI-compatible endpoint.</p>
          <.input
            field={@form[:ai_base_url]}
            label="Base URL"
            placeholder="https://api.openai.com/v1"
          />
          <div class="fieldset mb-2">
            <.input field={@form[:ai_model]} label="Model" list="ai-models" autocomplete="off" />
            <datalist id="ai-models">
              <option :for={m <- @models} value={m}></option>
            </datalist>
            <div class="flex flex-wrap items-center gap-3">
              <button
                type="button"
                id="load-models"
                phx-click="load_models"
                class="btn btn-sm"
                disabled={:models in @busy}
              >
                <.icon name="hero-arrow-path" class="size-4" /> Load models
              </button>
              <span :if={@models != []} class="text-sm opacity-70">
                Pick from the list or type any model name.
              </span>
            </div>
            <.result id="models-result" result={@results[:models]} busy={:models in @busy} />
          </div>
          <.secret form={@form} field={:ai_api_key} setting={@setting} labels={@secret_labels} />
          <.test_button id="test-ai" event="test_ai" busy={:ai in @busy} label="Test connection" />
          <.result id="ai-result" result={@results[:ai]} busy={:ai in @busy} />
        </.section>

        <.section title="Studio (speech)" icon="hero-speaker-wave" id="section-studio">
          <.input
            field={@form[:studio_url]}
            label="URL"
            placeholder="http://faster-qwen3-tts-studio:7860"
          />
          <.input field={@form[:studio_model]} label="Model" />
          <.secret form={@form} field={:studio_api_key} setting={@setting} labels={@secret_labels} />
          <.test_button
            id="test-studio"
            event="test_studio"
            busy={:studio in @busy}
            label="Test connection"
          />
          <.result id="studio-result" result={@results[:studio]} busy={:studio in @busy} />
        </.section>

        <.section title="Publishing storage (S3)" icon="hero-cloud-arrow-up" id="section-s3">
          <p class="text-sm opacity-70">
            Any S3-compatible service. The public URL must serve objects anonymously.
          </p>
          <div class="grid gap-x-4 sm:grid-cols-2">
            <.input field={@form[:s3_endpoint]} label="Endpoint" placeholder="https://s3.example.com" />
            <.input field={@form[:s3_region]} label="Region" />
            <.input field={@form[:s3_bucket]} label="Bucket" />
            <.input field={@form[:s3_prefix]} label="Key prefix" />
            <.input
              field={@form[:s3_public_base_url]}
              label="Public base URL"
              placeholder="https://cdn.example.com/bucket"
            />
          </div>
          <div class="grid gap-x-4 sm:grid-cols-2">
            <.secret form={@form} field={:s3_access_key} setting={@setting} labels={@secret_labels} />
            <.secret form={@form} field={:s3_secret_key} setting={@setting} labels={@secret_labels} />
          </div>
          <.test_button id="test-s3" event="test_s3" busy={:s3 in @busy} label="Test upload" />
          <.result id="s3-result" result={@results[:s3]} busy={:s3 in @busy} />
        </.section>

        <.section title="One-offs feed" icon="hero-rss" id="section-oneoffs">
          <p class="text-sm opacity-70">The shared feed for episodes that do not belong to a show.</p>
          <div class="grid gap-x-4 sm:grid-cols-2">
            <.input field={@form[:oneoffs_title]} label="Title" />
            <.input field={@form[:oneoffs_author]} label="Author" />
            <.input
              field={@form[:oneoffs_category]}
              type="select"
              label="Category"
              prompt="No category"
              options={category_options()}
            />
            <.input field={@form[:oneoffs_language]} label="Language" placeholder="en" />
            <.input
              field={@form[:oneoffs_cover_style]}
              type="select"
              label="Cover style"
              prompt={"Default (#{Cover.default_style()})"}
              options={cover_style_options()}
            />
          </div>
          <.cover_preview id="oneoffs-cover-preview" src={@preview_src} error={@preview_error} />
          <.input field={@form[:oneoffs_description]} type="textarea" label="Description" rows="3" />
          <.input field={@form[:oneoffs_owner_email]} type="email" label="Owner email" />
          <p id="owner-email-warning" class="-mt-1 mb-2 flex items-center gap-2 text-sm text-warning">
            <.icon name="hero-exclamation-triangle" class="size-4" />
            The owner email is visible in a public feed.
          </p>
          <.input field={@form[:oneoffs_explicit]} type="checkbox" label="Contains explicit content" />
        </.section>

        <div class="flex justify-end">
          <button
            type="submit"
            id="save-settings"
            class="btn btn-primary"
            phx-disable-with="Saving..."
          >
            <.icon name="hero-check" class="size-5" /> Save settings
          </button>
        </div>
      </.form>
    </Layouts.app>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :icon, :string, required: true
  slot :inner_block, required: true

  defp section(assigns) do
    ~H"""
    <section id={@id} class="card border border-base-300 bg-base-100 shadow-sm">
      <div class="card-body gap-2">
        <h2 class="card-title">
          <.icon name={@icon} class="size-5 text-primary" /> {@title}
        </h2>
        {render_slot(@inner_block)}
      </div>
    </section>
    """
  end

  attr :form, :any, required: true
  attr :field, :atom, required: true
  attr :setting, :any, required: true
  attr :labels, :map, required: true

  # The stored value is never rendered; only the masked tail is shown.
  defp secret(assigns) do
    assigns = assign(assigns, :stored, Map.get(assigns.setting, assigns.field))

    ~H"""
    <div id={"secret-#{@field}"} class="mb-2">
      <.input
        field={@form[@field]}
        type="password"
        label={@labels[@field]}
        value=""
        autocomplete="new-password"
        placeholder={if @stored in [nil, ""], do: "", else: "Leave blank to keep the stored value"}
      />
      <div class="-mt-1 flex items-center gap-3 text-sm">
        <span id={"mask-#{@field}"} class="opacity-70">Stored: {Settings.mask(@stored)}</span>
        <button
          :if={@stored not in [nil, ""]}
          type="button"
          id={"clear-#{@field}"}
          phx-click="clear_secret"
          phx-value-key={@field}
          data-confirm="Remove the stored value?"
          class="link link-error"
        >
          Clear
        </button>
      </div>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :event, :string, required: true
  attr :label, :string, required: true
  attr :busy, :boolean, default: false

  defp test_button(assigns) do
    ~H"""
    <div>
      <button
        type="button"
        id={@id}
        phx-click={@event}
        class="btn btn-outline btn-sm"
        disabled={@busy}
      >
        <span :if={@busy} class="loading loading-spinner loading-xs"></span>
        <.icon :if={!@busy} name="hero-bolt" class="size-4" />
        {@label}
      </button>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :result, :any, default: nil
  attr :busy, :boolean, default: false

  defp result(assigns) do
    ~H"""
    <p :if={@busy} id={@id} class="text-sm opacity-70">Working…</p>
    <p
      :if={!@busy and match?({:ok, _}, @result)}
      id={@id}
      class="flex items-center gap-2 text-sm text-success"
    >
      <.icon name="hero-check-circle" class="size-5" /> {elem(@result, 1)}
    </p>
    <p
      :if={!@busy and match?({:error, _}, @result)}
      id={@id}
      class="flex items-start gap-2 break-all text-sm text-error"
    >
      <.icon name="hero-x-circle" class="size-5 shrink-0" /> {elem(@result, 1)}
    </p>
    """
  end
end
