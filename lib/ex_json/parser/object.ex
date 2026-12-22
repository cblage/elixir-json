defmodule ExJSON.Parser.Object do
  @moduledoc """
  Implements a JSON Object Parser for Bitstring values
  """

  alias ExJSON.Parser

  @doc """
  parses a valid JSON object value, returns its elixir representation

  ## Examples

      iex> ExJSON.Parser.Object.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ExJSON.Parser.Object.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ExJSON.Parser.Object.parse "[] "
      {:error, {:unexpected_token, "[] "}}

      iex> ExJSON.Parser.Object.parse "[]"
      {:error, {:unexpected_token, "[]"}}

      iex> ExJSON.Parser.Object.parse "[\\\"foo\\\", 1, 2, 1.5] lala"
      {:error, {:unexpected_token, "[\\\"foo\\\", 1, 2, 1.5] lala"}}

      iex> ExJSON.Parser.Object.parse "{\\\"result\\\": \\\"this will be a elixir result\\\"} lalal"
      {:ok, Enum.into([{"result", "this will be a elixir result"}], Map.new), " lalal"}
  """
  defdelegate parse(json), to: Parser, as: :parse_object
end
