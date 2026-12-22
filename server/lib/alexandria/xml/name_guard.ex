defmodule Alexandria.XML.NameGuard do
  @moduledoc """
  Screens element and attribute names before untrusted XML reaches `:xmerl_scan`.

  xmerl turns every name (and processing instruction target, and declared
  charset) into an atom. Atoms are never garbage collected, so letting an
  untrusted document choose them can exhaust the atom table and crash the VM.

  Processing instructions, including the XML declaration, are always removed
  (their newlines are kept so line numbers stay correct). Text, comments, and
  CDATA pass through unchanged.
  """

  @whitespace [?\s, ?\t, ?\r, ?\n]

  @doc """
  Returns `{:ok, xml}` when every name is allowed, otherwise the first offender
  as `{:error, {:element | :attribute, name, line}}`. Input that cannot be
  tokenized is `{:error, {:malformed, line}}` and must not be parsed.
  """
  def reject_unknown(xml, elements, attributes) when is_binary(xml),
    do: run(xml, %{elements: elements, attributes: attributes, replacement: nil})

  @doc """
  Removes attributes that are not allowed and renames elements that are not
  allowed to `replacement`, which the caller is expected to discard.
  """
  def neutralize_unknown(xml, elements, attributes, replacement) when is_binary(xml),
    do: run(xml, %{elements: elements, attributes: attributes, replacement: replacement})

  defp run(xml, rules) do
    {:ok, xml |> content(1, rules, []) |> Enum.reverse() |> IO.iodata_to_binary()}
  catch
    {:name_guard, error} -> {:error, error}
  end

  defp content(bin, line, rules, acc) do
    case :binary.match(bin, "<") do
      :nomatch ->
        [bin | acc]

      {pos, 1} ->
        <<text::binary-size(^pos), rest::binary>> = bin
        markup(rest, line + newlines(text), rules, [text | acc])
    end
  end

  defp markup(<<"<!--", rest::binary>>, line, rules, acc),
    do: copy_until(rest, "<!--", "-->", line, rules, acc)

  defp markup(<<"<![CDATA[", rest::binary>>, line, rules, acc),
    do: copy_until(rest, "<![CDATA[", "]]>", line, rules, acc)

  defp markup(<<"<?", rest::binary>>, line, rules, acc) do
    {body, rest} = split(rest, "?>", line)
    count = newlines(body)
    content(rest, line + count, rules, [String.duplicate("\n", count) | acc])
  end

  defp markup(<<"<!", _::binary>>, line, _rules, _acc), do: fail({:malformed, line})

  defp markup(<<"</", rest::binary>>, line, rules, acc) do
    {name, rest} = take_name(rest, line)
    {space, rest} = split(rest, ">", line)
    if String.trim(space) != "", do: fail({:malformed, line})
    content(rest, line + newlines(space), rules, [["</", element(name, line, rules), space, ">"] | acc])
  end

  defp markup(<<"<", rest::binary>>, line, rules, acc) do
    {name, rest} = take_name(rest, line)
    attributes(rest, line, rules, [["<", element(name, line, rules)] | acc])
  end

  defp attributes(bin, line, rules, acc) do
    {space, rest} = take_space(bin)
    line = line + newlines(space)

    case rest do
      <<">", rest::binary>> ->
        content(rest, line, rules, [[space, ">"] | acc])

      <<"/>", rest::binary>> ->
        content(rest, line, rules, [[space, "/>"] | acc])

      _ when space == "" ->
        fail({:malformed, line})

      _ ->
        {name, rest} = take_name(rest, line)
        {value, rest} = attribute_value(rest, line)
        next_line = line + newlines(value)

        if MapSet.member?(rules.attributes, name) do
          attributes(rest, next_line, rules, [[space, name, value] | acc])
        else
          if is_nil(rules.replacement), do: fail({:attribute, name, line})
          attributes(rest, next_line, rules, [[space, String.duplicate("\n", newlines(value))] | acc])
        end
    end
  end

  # Returns the raw `="value"` text, including any whitespace around `=`.
  defp attribute_value(bin, line) do
    {before, rest} = take_space(bin)

    with <<"=", rest::binary>> <- rest,
         {space, <<quote, rest::binary>>} when quote in [?", ?'] <- take_space(rest) do
      {value, rest} = split(rest, <<quote>>, line)
      {IO.iodata_to_binary([before, "=", space, quote, value, quote]), rest}
    else
      _ -> fail({:malformed, line})
    end
  end

  defp element(name, line, rules) do
    cond do
      MapSet.member?(rules.elements, name) -> name
      is_nil(rules.replacement) -> fail({:element, name, line})
      true -> rules.replacement
    end
  end

  defp copy_until(rest, open, close, line, rules, acc) do
    {body, rest} = split(rest, close, line)
    content(rest, line + newlines(body), rules, [[open, body, close] | acc])
  end

  defp split(bin, separator, line) do
    case :binary.split(bin, separator) do
      [before, rest] -> {before, rest}
      [_] -> fail({:malformed, line})
    end
  end

  defp take_name(bin, line) do
    case name_length(bin, 0) do
      0 ->
        fail({:malformed, line})

      length ->
        <<name::binary-size(^length), rest::binary>> = bin
        {name, rest}
    end
  end

  defp name_length(<<c, rest::binary>>, n)
       when c not in @whitespace and c not in [?/, ?>, ?<, ?=, ?", ?'],
       do: name_length(rest, n + 1)

  defp name_length(_, n), do: n

  defp take_space(bin) do
    length = space_length(bin, 0)
    <<space::binary-size(^length), rest::binary>> = bin
    {space, rest}
  end

  defp space_length(<<c, rest::binary>>, n) when c in @whitespace, do: space_length(rest, n + 1)
  defp space_length(_, n), do: n

  defp newlines(bin), do: bin |> :binary.matches("\n") |> length()

  defp fail(error), do: throw({:name_guard, error})
end
