# :xmerl ships with OTP but is not in the app's extra_applications, so put it on the code path.
for dir <- Path.wildcard(Path.join([to_string(:code.root_dir()), "lib", "xmerl-*", "ebin"])) do
  Code.prepend_path(dir)
end

defmodule Promptly.Publishing.XmlHelper do
  @moduledoc false

  @doc "Parse XML with :xmerl (raises when it is not well-formed)."
  def parse(xml) do
    {doc, _} =
      apply(:xmerl_scan, :string, [:binary.bin_to_list(xml), [namespace_conformant: false]])

    doc
  end

  def texts(doc, xpath) do
    for el <- xpath(doc, xpath), do: text_of(el)
  end

  def attr(doc, xpath) do
    for {:xmlAttribute, _, _, _, _, _, _, _, v, _} <- xpath(doc, xpath), do: to_string(v)
  end

  defp xpath(doc, path), do: apply(:xmerl_xpath, :string, [String.to_charlist(path), doc])

  defp text_of({:xmlElement, _, _, _, _, _, _, _, content, _, _, _}) do
    content
    |> Enum.map(fn
      {:xmlText, _, _, _, v, _} -> to_string(v)
      el -> text_of(el)
    end)
    |> Enum.join()
  end
end
