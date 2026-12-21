defmodule ElixirJSON.Parser.String do
  @moduledoc """
  Implements a JSON String Parser for Bitstring values
  """

  alias ElixirJSON.Parser

  @doc """
  parses a valid JSON string, returns its elixir representation

  ## Examples

      iex> ElixirJSON.Parser.String.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ElixirJSON.Parser.String.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ElixirJSON.Parser.String.parse "-hello"
      {:error, {:unexpected_token, "-hello"}}

      iex> ElixirJSON.Parser.String.parse "129245"
      {:error, {:unexpected_token, "129245"}}

      iex> ElixirJSON.Parser.String.parse "\\\"7.something\\\""
      {:ok, "7.something", ""}

      iex> ElixirJSON.Parser.String.parse "\\\"-88.22suffix\\\" foo bar"
      {:ok, "-88.22suffix", " foo bar"}

      iex> ElixirJSON.Parser.String.parse "\\\"star -> \\\\u272d <- star\\\""
      {:ok, "star -> ✭ <- star", ""}

      iex> ElixirJSON.Parser.String.parse "\\\"\\\\u00df ist wunderbar\\\""
      {:ok, "ß ist wunderbar", ""}

      iex> ElixirJSON.Parser.String.parse "\\\"Rafaëlla\\\" foo bar"
      {:ok, "Rafaëlla", " foo bar"}

      iex> ElixirJSON.Parser.String.parse "\\\"Éloise woot\\\" Éloise"
      {:ok, "Éloise woot", " Éloise"}
  """
  defdelegate parse(json), to: Parser, as: :parse_string
end
