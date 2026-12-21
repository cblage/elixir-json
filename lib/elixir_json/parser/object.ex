defmodule ElixirJSON.Parser.Object do
  @moduledoc """
  Implements a JSON Object Parser for Bitstring values
  """

  alias ElixirJSON.Parser, as: Parser

  @doc """
  parses a valid JSON object value, returns its elixir representation

  ## Examples

      iex> ElixirJSON.Parser.Object.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ElixirJSON.Parser.Object.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ElixirJSON.Parser.Object.parse "[] "
      {:error, {:unexpected_token, "[] "}}

      iex> ElixirJSON.Parser.Object.parse "[]"
      {:error, {:unexpected_token, "[]"}}

      iex> ElixirJSON.Parser.Object.parse "[\\\"foo\\\", 1, 2, 1.5] lala"
      {:error, {:unexpected_token, "[\\\"foo\\\", 1, 2, 1.5] lala"}}

      iex> ElixirJSON.Parser.Object.parse "{\\\"result\\\": \\\"this will be a elixir result\\\"} lalal"
      {:ok, Enum.into([{"result", "this will be a elixir result"}], Map.new), " lalal"}
  """
  def parse(<<?{, rest::binary>>) do
    case skip_whitespace(rest) do
      <<?}, after_close::binary>> -> {:ok, %{}, after_close}
      <<>> -> {:error, :unexpected_end_of_buffer}
      trimmed -> parse_object_pair(trimmed, [])
    end
  end

  def parse(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse(json), do: {:error, {:unexpected_token, json}}

  defp parse_object_pair(<<?", _::binary>> = json, acc) do
    case Parser.String.parse(json) do
      {:ok, key, after_key} ->
        parse_colon(skip_whitespace(after_key), key, acc)

      {:error, _} = error ->
        error
    end
  end

  defp parse_object_pair(<<>>, _acc), do: {:error, :unexpected_end_of_buffer}
  defp parse_object_pair(json, _acc), do: {:error, {:unexpected_token, json}}

  defp parse_colon(<<?:, after_colon::binary>>, key, acc) do
    case Parser.parse(skip_whitespace(after_colon)) do
      {:ok, value, after_value} ->
        parse_after_value(skip_whitespace(after_value), [{key, value} | acc])

      {:error, _} = error ->
        error
    end
  end

  defp parse_colon(<<>>, _key, _acc), do: {:error, :unexpected_end_of_buffer}
  defp parse_colon(other, _key, _acc), do: {:error, {:unexpected_token, other}}

  defp parse_after_value(<<?,, after_comma::binary>>, acc) do
    case skip_whitespace(after_comma) do
      <<>> -> {:error, :unexpected_end_of_buffer}
      next_json -> parse_object_pair(next_json, acc)
    end
  end

  defp parse_after_value(<<?}, rest::binary>>, acc) do
    {:ok, :maps.from_list(:lists.reverse(acc)), rest}
  end

  defp parse_after_value(<<>>, _acc), do: {:error, :unexpected_end_of_buffer}
  defp parse_after_value(other, _acc), do: {:error, {:unexpected_token, other}}

  defp skip_whitespace(<<c, rest::binary>>) when c in [?\s, ?\n, ?\r, ?\t],
    do: skip_whitespace(rest)

  defp skip_whitespace(bin), do: bin
end
