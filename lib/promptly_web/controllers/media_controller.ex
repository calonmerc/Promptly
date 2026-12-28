defmodule PromptlyWeb.MediaController do
  use PromptlyWeb, :controller

  def show(conn, _params), do: send_resp(conn, 404, "not built yet")
end
