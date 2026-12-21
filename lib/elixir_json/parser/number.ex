defmodule ElixirJSON.Parser.Number do
  @moduledoc """
  Implements a JSON Numeber Parser for Bitstring values
  """

  alias ElixirJSON.Parser

  @doc """
  parses a valid JSON numerical value, returns its elixir numerical representation

  ## Examples

      iex> ElixirJSON.Parser.Number.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ElixirJSON.Parser.Number.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ElixirJSON.Parser.Number.parse "-hello"
      {:error, {:unexpected_token, "hello"}}

      iex> ElixirJSON.Parser.Number.parse "129245"
      {:ok, 129245, ""}

      iex> ElixirJSON.Parser.Number.parse "7.something"
      {:ok, 7, ".something"}

      iex> ElixirJSON.Parser.Number.parse "7.4566something"
      {:ok, 7.4566, "something"}

      iex> ElixirJSON.Parser.Number.parse "-88.22suffix"
      {:ok, -88.22, "suffix"}

      iex> ElixirJSON.Parser.Number.parse "-12e4and then some"
      {:ok, -1.2e+5, "and then some"}

      iex> ElixirJSON.Parser.Number.parse "7842490016E-12-and more"
      {:ok, 7.842490016e-3, "-and more"}
  """
  defdelegate parse(json), to: Parser, as: :parse_number
end
