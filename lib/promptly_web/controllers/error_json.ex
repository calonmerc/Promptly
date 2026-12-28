defmodule PromptlyWeb.ErrorJSON do
  @moduledoc """
  This module is invoked by your endpoint in case of errors on JSON requests.

  See config/config.exs.
  """

  # If you want to customize a particular status code,
  # you may add your own clauses, such as:
  #
  # def render("500.json", _assigns) do
  #   %{errors: %{detail: "Internal Server Error"}}
  # end

  # By default, Phoenix returns the status message from
  # the template name. For example, "404.json" becomes
  # "Not Found".
  # Same shape as the documented API `Error` schema: {"error": {"code", "message"}}.
  def render(template, _assigns) do
    message = Phoenix.Controller.status_message_from_template(template)

    code =
      message
      |> String.downcase()
      |> String.replace(~r/[^a-z0-9]+/, "_")
      |> String.trim("_")

    %{error: %{code: code, message: message}}
  end
end
