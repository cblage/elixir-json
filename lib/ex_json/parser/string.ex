defmodule ExJSON.Parser.String do
  @moduledoc """
  Implements a JSON String Parser for Bitstring values
  """

  import Bitwise

  alias ExJSON.Parser
  alias ExJSON.Parser.Unicode

  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080

  @doc """
  parses a valid JSON string, returns its elixir representation

  ## Examples

      iex> ExJSON.Parser.String.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ExJSON.Parser.String.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ExJSON.Parser.String.parse "-hello"
      {:error, {:unexpected_token, "-hello"}}

      iex> ExJSON.Parser.String.parse "129245"
      {:error, {:unexpected_token, "129245"}}

      iex> ExJSON.Parser.String.parse "\\\"7.something\\\""
      {:ok, "7.something", ""}

      iex> ExJSON.Parser.String.parse "\\\"-88.22suffix\\\" foo bar"
      {:ok, "-88.22suffix", " foo bar"}

      iex> ExJSON.Parser.String.parse "\\\"star -> \\\\u272d <- star\\\""
      {:ok, "star -> ✭ <- star", ""}

      iex> ExJSON.Parser.String.parse "\\\"\\\\u00df ist wunderbar\\\""
      {:ok, "ß ist wunderbar", ""}

      iex> ExJSON.Parser.String.parse "\\\"Rafaëlla\\\" foo bar"
      {:ok, "Rafaëlla", " foo bar"}

      iex> ExJSON.Parser.String.parse "\\\"Éloise woot\\\" Éloise"
      {:ok, "Éloise woot", " Éloise"}
  """
  defdelegate parse(json), to: Parser, as: :parse_string

  # Throws the first error of the string that starts at `start`. The parsers read strings with
  # `ExJSON.Parser.Words`, which finds only that a string is not valid.
  @doc false
  @spec throw_error(binary(), non_neg_integer()) :: no_return()
  def throw_error(orig, start) do
    str = binary_part(orig, start, byte_size(orig) - start)
    find_error(str, str, true)
  end

  # True when no byte of the word is `"`, `\`, or a control character (see `ExJSON.Words`).
  defguardp text7?(w)
            when (((bxor(w &&& @low7, 0x02020202020202) + 0x5F5F5F5F5F5F5F &&&
                      bxor(w &&& @low7, 0x5C5C5C5C5C5C5C) + @low7) ||| w) &&& @high7) == @high7

  defguardp hex?(c) when c in ?0..?9 or c in ?A..?F or c in ?a..?f

  # `first?` is true until the first backslash. The UTF-8 of the text before that backslash is
  # checked at the backslash, and all other UTF-8 at the end of the string.
  defp find_error(<<w::56, rest::binary>>, str, first?) when text7?(w),
    do: find_error(rest, str, first?)

  defp find_error(<<?", _::binary>> = bin, str, _first?),
    do: throw_token(str, valid_size(str, byte_size(str) - byte_size(bin)))

  defp find_error(<<?\\, _::binary>> = bin, str, true) do
    size = byte_size(str) - byte_size(bin)

    case valid_size(str, size) do
      ^size -> find_error(bin, str, false)
      valid -> throw_token(str, valid)
    end
  end

  # A character that is not a surrogate (D800 to DFFF)
  defp find_error(<<?\\, ?u, a, b, c, d, rest::binary>>, str, false)
       when a not in ~c(dD) and hex?(a) and hex?(b) and hex?(c) and hex?(d),
       do: find_error(rest, str, false)

  # `Unicode.parse/1` copies its input: with more than the bytes of one escape, the time for many
  # escapes is quadratic.
  defp find_error(<<?\\, ?u, _::binary>> = bin, str, false) do
    escape = binary_part(bin, 0, min(12, byte_size(bin)))

    case Unicode.parse(escape) do
      {:ok, _char, rest} ->
        size = byte_size(escape) - byte_size(rest)
        <<_::binary-size(^size), rest::binary>> = bin
        find_error(rest, str, false)

      {:error, _reason} ->
        {:error, reason} = Unicode.parse(bin)
        throw(reason)
    end
  end

  defp find_error(<<?\\, c, rest::binary>>, str, false) when c in ~c("\\/bfnrt),
    do: find_error(rest, str, false)

  defp find_error(<<c, rest::binary>>, str, first?) when c >= 0x20 and c != ?\\,
    do: find_error(rest, str, first?)

  defp find_error(bin, _str, _first?) when bin in [<<>>, <<?\\>>],
    do: throw(:unexpected_end_of_buffer)

  defp find_error(bin, _str, _first?), do: throw({:unexpected_token, bin})

  # The number of bytes before the first byte that is not UTF-8, in the first `size` bytes.
  defp valid_size(str, size) do
    case :unicode.characters_to_binary(binary_part(str, 0, size)) do
      {_, valid, _} -> byte_size(valid)
      _ -> size
    end
  end

  defp throw_token(str, pos),
    do: throw({:unexpected_token, binary_part(str, pos, byte_size(str) - pos)})
end
