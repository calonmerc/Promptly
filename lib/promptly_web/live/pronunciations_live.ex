defmodule PromptlyWeb.PronunciationsLive do
  use PromptlyWeb, :live_view

  def mount(_params, _session, socket), do: {:ok, socket}

  def render(assigns) do
    ~H"""
    <Layouts.app flash={@flash}>
      <p>PronunciationsLive: not built yet</p>
    </Layouts.app>
    """
  end
end
