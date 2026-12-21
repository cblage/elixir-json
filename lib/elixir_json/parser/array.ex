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
  defdelegate parse(json), to: Parser, as: :parse_array
end
