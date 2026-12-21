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
  defdelegate parse(json), to: Parser, as: :parse_object
end
