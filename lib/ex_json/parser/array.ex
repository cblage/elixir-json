defmodule ExJSON.Parser.Array do
  @moduledoc """
  Implements a JSON Array Parser for Bitstring values
  """

  alias ExJSON.Parser

  @doc """
  parses a valid JSON array value, returns its elixir list representation

  ## Examples

      iex> ExJSON.Parser.Array.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ExJSON.Parser.Array.parse "[1, 2 "
      {:error, :unexpected_end_of_buffer}

      iex> ExJSON.Parser.Array.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ExJSON.Parser.Array.parse "[] lala"
      {:ok, [], " lala"}

      iex> ExJSON.Parser.Array.parse "[]"
      {:ok, [], ""}

      iex> ExJSON.Parser.Array.parse "[\\\"foo\\\", 1, 2, 1.5] lala"
      {:ok, ["foo", 1, 2, 1.5], " lala"}
  """
  defdelegate parse(json), to: Parser, as: :parse_array
end
