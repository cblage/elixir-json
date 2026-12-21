defmodule ElixirJSON.Parser.String do
  @moduledoc """
  Implements a JSON String Parser for Bitstring values
  """

  alias ElixirJSON.Parser.Unicode, as: UnicodeParser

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
  def parse(<<?", json::binary>>), do: parse_string_contents(json, <<>>)
  def parse(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse(json), do: {:error, {:unexpected_token, json}}

  defp parse_string_contents(<<>>, _acc), do: {:error, :unexpected_end_of_buffer}

  defp parse_string_contents(<<?", rest::binary>>, acc) do
    {:ok, acc, rest}
  end

  defp parse_string_contents(<<?\\, ?u, _::binary>> = bin, acc) do
    case UnicodeParser.parse(bin) do
      {:ok, <<_::utf8>> = decoded, after_codepoint} ->
        parse_string_contents(after_codepoint, <<acc::binary, decoded::binary>>)

      {:ok, _other, _after_codepoint} ->
        {:error, {:unexpected_token, bin}}

      {:error, _} = error ->
        error
    end
  end

  defp parse_string_contents(<<?\\, rest::binary>>, acc) do
    parse_escape(rest, acc)
  end

  defp parse_string_contents(<<char, rest::binary>>, acc) when char >= 0x20 and char < 0x80 do
    parse_string_contents(rest, <<acc::binary, char>>)
  end

  defp parse_string_contents(<<char, _::binary>> = bin, _acc) when char < 0x20 do
    {:error, {:unexpected_token, bin}}
  end

  defp parse_string_contents(<<char::utf8, rest::binary>>, acc) do
    parse_string_contents(rest, <<acc::binary, char::utf8>>)
  end

  defp parse_string_contents(bin, _acc) do
    {:error, {:unexpected_token, bin}}
  end

  defp parse_escape(<<?", rest::binary>>, acc),
    do: parse_string_contents(rest, <<acc::binary, ?">>)

  defp parse_escape(<<?\\, rest::binary>>, acc),
    do: parse_string_contents(rest, <<acc::binary, ?\\>>)

  defp parse_escape(<<?/, rest::binary>>, acc),
    do: parse_string_contents(rest, <<acc::binary, ?/>>)

  defp parse_escape(<<?b, rest::binary>>, acc),
    do: parse_string_contents(rest, <<acc::binary, ?\b>>)

  defp parse_escape(<<?f, rest::binary>>, acc),
    do: parse_string_contents(rest, <<acc::binary, ?\f>>)

  defp parse_escape(<<?n, rest::binary>>, acc),
    do: parse_string_contents(rest, <<acc::binary, ?\n>>)

  defp parse_escape(<<?r, rest::binary>>, acc),
    do: parse_string_contents(rest, <<acc::binary, ?\r>>)

  defp parse_escape(<<?t, rest::binary>>, acc),
    do: parse_string_contents(rest, <<acc::binary, ?\t>>)

  defp parse_escape(<<>>, _acc), do: {:error, :unexpected_end_of_buffer}

  defp parse_escape(rest, _acc), do: {:error, {:unexpected_token, <<?\\, rest::binary>>}}
end
