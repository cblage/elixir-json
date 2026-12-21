defmodule ExJSON.Parser.Unicode do
  @moduledoc """
  Implements a JSON Unicode Parser for Bitstring values
  """

  import Bitwise

  @doc """
  Parses a valid escaped Unicode sequence (`\\uXXXX` or UTF-16 surrogate pair) and returns the
  decoded string plus the remaining binary.

  ## Examples

      iex> ExJSON.Parser.Unicode.parse("")
      {:error, :unexpected_end_of_buffer}

      iex> ExJSON.Parser.Unicode.parse("face0ff")
      {:error, {:unexpected_token, "face0ff"}}

      iex> ExJSON.Parser.Unicode.parse("\\\\u0041rest")
      {:ok, "A", "rest"}

      iex> ExJSON.Parser.Unicode.parse("\\\\uD83D\\\\uDE0D")
      {:ok, "😍", ""}

  """
  def parse(<<?\\, ?u, a, b, c, d, rest::binary>>) do
    case decode_hex4(a, b, c, d, rest) do
      {:ok, code} when code >= 0xD800 and code <= 0xDBFF ->
        parse_low_surrogate(rest, code)

      {:ok, code} when code >= 0xDC00 and code <= 0xDFFF ->
        {:error, {:unexpected_token, <<a, b, c, d, rest::binary>>}}

      {:ok, code} ->
        {:ok, <<code::utf8>>, rest}

      {:error, _} = error ->
        error
    end
  end

  def parse(<<?\\, ?u, rest::binary>>), do: truncated_hex_error(rest)
  def parse(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse(json), do: {:error, {:unexpected_token, json}}

  defp parse_low_surrogate(<<?\\, ?u, e, f, g, h, rest::binary>>, high) do
    case decode_hex4(e, f, g, h, rest) do
      {:ok, low} when low >= 0xDC00 and low <= 0xDFFF ->
        complete = 0x10000 + ((high &&& 0x3FF) <<< 10) + (low &&& 0x3FF)
        {:ok, <<complete::utf8>>, rest}

      {:ok, _other} ->
        {:error, {:unexpected_token, <<?\\, ?u, e, f, g, h, rest::binary>>}}

      {:error, _} = error ->
        error
    end
  end

  defp parse_low_surrogate(<<?\\, ?u, rest::binary>>, _high), do: truncated_hex_error(rest)
  defp parse_low_surrogate(<<>>, _high), do: {:error, :unexpected_end_of_buffer}
  defp parse_low_surrogate(<<?\\>>, _high), do: {:error, :unexpected_end_of_buffer}
  defp parse_low_surrogate(rest, _high), do: {:error, {:unexpected_token, rest}}

  defp decode_hex4(a, b, c, d, rest) do
    with {:ok, v1} <- hex_nibble(a, <<a, b, c, d, rest::binary>>),
         {:ok, v2} <- hex_nibble(b, <<b, c, d, rest::binary>>),
         {:ok, v3} <- hex_nibble(c, <<c, d, rest::binary>>),
         {:ok, v4} <- hex_nibble(d, <<d, rest::binary>>) do
      {:ok, v1 <<< 12 ||| v2 <<< 8 ||| v3 <<< 4 ||| v4}
    end
  end

  defp hex_nibble(c, _err) when c in ?0..?9, do: {:ok, c - ?0}
  defp hex_nibble(c, _err) when c in ?a..?f, do: {:ok, c - ?a + 10}
  defp hex_nibble(c, _err) when c in ?A..?F, do: {:ok, c - ?A + 10}
  defp hex_nibble(_c, err), do: {:error, {:unexpected_token, err}}

  defp truncated_hex_error(<<>>), do: {:error, :unexpected_end_of_buffer}

  defp truncated_hex_error(<<c, rest::binary>> = bin) do
    case hex_nibble(c, bin) do
      {:ok, _} -> truncated_hex_error(rest)
      {:error, _} = error -> error
    end
  end
end
