defmodule ElixirJSON.Parser do
  @moduledoc """
  Implements a JSON Parser for Bitstring values
  """

  alias ElixirJSON.Parser, as: Parser
  alias Parser.Array, as: ArrayParser
  alias Parser.Number, as: NumberParser
  alias Parser.Object, as: ObjectParser
  alias Parser.String, as: StringParser

  @doc """
  parses a valid JSON value, returns its elixir representation

  ## Examples

      iex> ElixirJSON.Parser.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ElixirJSON.Parser.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ElixirJSON.Parser.parse "-hello"
      {:error, {:unexpected_token, "-hello"}}

      iex> ElixirJSON.Parser.parse "129245"
      {:ok, 129245, ""}

      iex> ElixirJSON.Parser.parse "7.something"
      {:ok, 7, ".something"}

      iex> ElixirJSON.Parser.parse "-88.22suffix"
      {:ok, -88.22, "suffix"}

      iex> ElixirJSON.Parser.parse "-12e4and then some"
      {:ok, -1.2e+5, "and then some"}

      iex> ElixirJSON.Parser.parse "7842490016E-12-and more"
      {:ok, 7.842490016e-3, "-and more"}

      iex> ElixirJSON.Parser.parse "null"
      {:ok, nil, ""}

      iex> ElixirJSON.Parser.parse "false"
      {:ok, false, ""}

      iex> ElixirJSON.Parser.parse "true"
      {:ok, true, ""}

      iex> ElixirJSON.Parser.parse "\\\"7.something\\\""
      {:ok, "7.something", ""}

      iex> ElixirJSON.Parser.parse "\\\"-88.22suffix\\\" foo bar"
      {:ok, "-88.22suffix", " foo bar"}

      iex> ElixirJSON.Parser.parse "\\\"star -> \\\\u272d <- star\\\""
      {:ok, "star -> ✭ <- star", ""}

      iex> ElixirJSON.Parser.parse "[]"
      {:ok, [], ""}

      iex> ElixirJSON.Parser.parse "[\\\"foo\\\", 1, 2, 1.5] lala"
      {:ok, ["foo", 1, 2, 1.5], " lala"}

      iex> ElixirJSON.Parser.parse "{\\\"result\\\": \\\"this will be a elixir result\\\"} lalal"
      {:ok, Enum.into([{"result", "this will be a elixir result"}], Map.new), " lalal"}
  """

  def parse(<<?[, _::binary>> = bin), do: ArrayParser.parse(bin)
  def parse(<<?{, _::binary>> = bin), do: ObjectParser.parse(bin)
  def parse(<<?", _::binary>> = bin), do: StringParser.parse(bin)
  def parse(<<?-, number, _::binary>> = bin) when number in ?0..?9, do: NumberParser.parse(bin)
  def parse(<<number, _::binary>> = bin) when number in ?0..?9, do: NumberParser.parse(bin)
  def parse(<<?n, ?u, ?l, ?l, rest::binary>>), do: {:ok, nil, rest}
  def parse(<<?t, ?r, ?u, ?e, rest::binary>>), do: {:ok, true, rest}
  def parse(<<?f, ?a, ?l, ?s, ?e, rest::binary>>), do: {:ok, false, rest}
  def parse(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse(json), do: {:error, {:unexpected_token, json}}
end
