defmodule PromptlyWeb.Api.FallbackController do
  @moduledoc "Turns `{:error, reason}` from API actions into the documented `Error` response."
  use Phoenix.Controller, formats: [:json]

  def call(conn, {:error, reason}) do
    {status, code, message} = describe(reason)
    respond(conn, status, code, message)
  end

  @doc "Send an Error body."
  def respond(conn, status, code, message) do
    conn
    |> Plug.Conn.put_status(status)
    |> json(%{error: %{code: code, message: message}})
  end

  defp describe(:not_found), do: {404, "not_found", "Not found."}
  defp describe({:not_found, what}), do: {404, "not_found", "#{what} was not found."}
  defp describe(:episode_not_found), do: {404, "not_found", "Episode not found."}
  defp describe(:version_not_found), do: {404, "version_not_found", "Version not found."}

  defp describe(:version_not_in_episode),
    do: {404, "version_not_found", "That version does not belong to this episode."}

  defp describe(:already_running),
    do: {409, "already_running", "The pipeline is already running for this episode."}

  defp describe(:not_published),
    do: {409, "not_published", "The episode is not published."}

  defp describe(:no_versions),
    do: {409, "not_rendered", "The episode has no rendered version yet."}

  defp describe(:version_size_missing),
    do: {409, "version_file_unavailable", "The version has no recorded file size."}

  defp describe({:missing_file, _}),
    do: {409, "version_file_unavailable", "The version's audio or cover file is missing."}

  defp describe({:size_mismatch, _, _}),
    do: {409, "version_file_unavailable", "The version's file does not match its recorded size."}

  defp describe(:private_show),
    do: {422, "private_show", "This show is private (not publishable), so it has no feed."}

  defp describe(:s3_not_configured),
    do:
      {422, "s3_not_configured",
       "S3 storage is not configured in Settings, so nothing can be published."}

  defp describe({:invalid, message}) when is_binary(message), do: {422, "invalid", message}

  defp describe(%Ecto.Changeset{} = changeset) do
    message =
      changeset
      |> Ecto.Changeset.traverse_errors(fn {msg, _} -> msg end)
      |> Enum.map_join("; ", fn {field, msgs} ->
        "#{field_name(field)} #{Enum.join(List.wrap(msgs), ", ")}"
      end)

    {422, "invalid", message}
  end

  defp describe({:http, status, body}),
    do: {502, "storage_error", "The storage server answered HTTP #{status}: #{body}"}

  defp describe({:file, reason}),
    do: {502, "storage_error", "A local file could not be read: #{inspect(reason)}"}

  defp describe({:invalid_key, key}),
    do: {502, "storage_error", "The storage object key is not allowed: #{key}"}

  defp describe(other),
    do: {502, "storage_error", "Storage or publishing failed: #{inspect(other)}"}

  defp field_name(:source_script), do: "script"
  defp field_name(field), do: field
end
