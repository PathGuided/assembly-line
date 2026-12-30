defmodule FactoryHarnessUi.Design.ElementChips do
  @moduledoc "Validate the untrusted frame descriptor before displaying or attaching it."
  @colors ~w(pine terracotta steel plum ochre)
  def color(index), do: Enum.at(@colors, rem(index, length(@colors)))

  def normalize(%{
        "tag" => tag,
        "body_path" => path,
        "classes" => classes,
        "dom_id" => id,
        "text_prefix" => text,
        "box" => box
      })
      when is_binary(tag) and is_list(path) and length(path) in 1..32 and is_list(classes) and
             length(classes) <= 32 and
             is_binary(id) and byte_size(id) <= 128 and is_binary(text) and byte_size(text) <= 480 and
             is_list(box) and length(box) == 4 do
    if Regex.match?(~r/\A[a-z][a-z0-9-]{0,31}\z/, tag) and
         Enum.all?(path, &(is_integer(&1) and &1 in 0..65535)) and
         Enum.all?(classes, &(is_binary(&1) and byte_size(&1) <= 128)) and
         Enum.all?(box, &(is_integer(&1) and &1 in 0..10000)) do
      {:ok,
       %{
         tag: tag,
         body_path: path,
         dom_id: if(id != "", do: id),
         classes: classes,
         text_prefix: text,
         box: box
       }}
    else
      :error
    end
  end

  def normalize(_), do: :error

  def format(target, screen, index) do
    "Target ##{index} on #{screen.html_rel} (body path is zero-based, box is x/y/w/h in basis points)\n" <>
      Jason.encode!(target)
  end
end
