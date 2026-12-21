defmodule ElixirJSON.Parser.Array do
  @moduledoc """
  Implements a JSON Array Parser for Bitstring values
  """

  alias ElixirJSON.Parser, as: Parser

  @doc """
  parses a valid JSON array value, returns its elixir list representation

  ## Examples

      iex> ElixirJSON.Parser.Array.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ElixirJSON.Parser.Array.parse "[1, 2 "
      {:error, :unexpected_end_of_buffer}

      iex> ElixirJSON.Parser.Array.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ElixirJSON.Parser.Array.parse "[] lala"
      {:ok, [], " lala"}

      iex> ElixirJSON.Parser.Array.parse "[]"
      {:ok, [], ""}

      iex> ElixirJSON.Parser.Array.parse "[\\\"foo\\\", 1, 2, 1.5] lala"
      {:ok, ["foo", 1, 2, 1.5], " lala"}
  """
  def parse(<<?[, rest::binary>>) do
    case skip_whitespace(rest) do
      <<?], after_close::binary>> -> {:ok, [], after_close}
      <<>> -> {:error, :unexpected_end_of_buffer}
      trimmed -> parse_array_elements(trimmed, [])
    end
  end

  def parse(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse(json), do: {:error, {:unexpected_token, json}}

  defp parse_array_elements(json, acc) do
    case Parser.parse(json) do
      {:ok, value, after_value} ->
        parse_after_element(skip_whitespace(after_value), [value | acc])

      {:error, _} = error ->
        error
    end
  end

  defp parse_after_element(<<?,, after_comma::binary>>, acc) do
    case skip_whitespace(after_comma) do
      <<>> -> {:error, :unexpected_end_of_buffer}
      next_json -> parse_array_elements(next_json, acc)
    end
  end

  defp parse_after_element(<<?], rest::binary>>, acc) do
    {:ok, :lists.reverse(acc), rest}
  end

  defp parse_after_element(<<>>, _acc), do: {:error, :unexpected_end_of_buffer}
  defp parse_after_element(other, _acc), do: {:error, {:unexpected_token, other}}

  defp skip_whitespace(<<c, rest::binary>>) when c in [?\s, ?\n, ?\r, ?\t],
    do: skip_whitespace(rest)

  defp skip_whitespace(bin), do: bin
end
