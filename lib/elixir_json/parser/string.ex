defmodule ElixirJSON.Parser.String do
  @moduledoc """
  Implements a JSON String Parser for Bitstring values
  """

  import Bitwise

  alias ElixirJSON.Parser

  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @add60_7 0x60606060606060
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C

  @hex_lut (for c <- ?0..?f do
              cond do
                c in ?0..?9 -> c - ?0
                c in ?A..?F -> c - ?A + 10
                c in ?a..?f -> c - ?a + 10
                true -> -1
              end
            end)
           |> List.to_tuple()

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

  @doc false
  def scan_escaped(rest, orig, start, len) do
    scan_esc_bs(rest, orig, start, len, <<>>)
  end

  defp scan_esc_bs(<<?u, a, b, c, d, rest::binary>>, orig, start, len, acc) do
    code = decode_hex4(a, b, c, d)

    cond do
      code < 0 ->
        throw_bad_hex4(a, b, c, d, rest)

      (code &&& 0xF800) != 0xD800 ->
        if len == 0 do
          scan_u_more(rest, orig, start + 6, acc, code)
        else
          acc2 = <<acc::binary, binary_part(orig, start, len)::binary, code::utf8>>
          scan_esc_scan(rest, orig, start + len + 6, 0, acc2)
        end

      code <= 0xDBFF ->
        acc2 = append_prefix(acc, orig, start, len)
        scan_esc_low_surr(rest, orig, start + len + 6, acc2, code)

      true ->
        throw({:unexpected_token, <<a, b, c, d, rest::binary>>})
    end
  end

  defp scan_esc_bs(<<?n, rest::binary>>, orig, start, len, acc),
    do:
      scan_esc_scan(
        rest,
        orig,
        start + len + 2,
        0,
        append_prefix_byte(acc, orig, start, len, ?\n)
      )

  defp scan_esc_bs(<<?", rest::binary>>, orig, start, len, acc),
    do:
      scan_esc_scan(rest, orig, start + len + 2, 0, append_prefix_byte(acc, orig, start, len, ?"))

  defp scan_esc_bs(<<?\\, rest::binary>>, orig, start, len, acc),
    do:
      scan_esc_scan(
        rest,
        orig,
        start + len + 2,
        0,
        append_prefix_byte(acc, orig, start, len, ?\\)
      )

  defp scan_esc_bs(<<?/, rest::binary>>, orig, start, len, acc),
    do:
      scan_esc_scan(rest, orig, start + len + 2, 0, append_prefix_byte(acc, orig, start, len, ?/))

  defp scan_esc_bs(<<?b, rest::binary>>, orig, start, len, acc),
    do:
      scan_esc_scan(
        rest,
        orig,
        start + len + 2,
        0,
        append_prefix_byte(acc, orig, start, len, ?\b)
      )

  defp scan_esc_bs(<<?f, rest::binary>>, orig, start, len, acc),
    do:
      scan_esc_scan(
        rest,
        orig,
        start + len + 2,
        0,
        append_prefix_byte(acc, orig, start, len, ?\f)
      )

  defp scan_esc_bs(<<?r, rest::binary>>, orig, start, len, acc),
    do:
      scan_esc_scan(
        rest,
        orig,
        start + len + 2,
        0,
        append_prefix_byte(acc, orig, start, len, ?\r)
      )

  defp scan_esc_bs(<<?t, rest::binary>>, orig, start, len, acc),
    do:
      scan_esc_scan(
        rest,
        orig,
        start + len + 2,
        0,
        append_prefix_byte(acc, orig, start, len, ?\t)
      )

  defp scan_esc_bs(<<?u, rest::binary>>, _orig, _start, _len, _acc), do: throw_truncated_hex(rest)
  defp scan_esc_bs(<<>>, _orig, _start, _len, _acc), do: throw(:unexpected_end_of_buffer)

  defp scan_esc_bs(rest, _orig, _start, _len, _acc),
    do: throw({:unexpected_token, <<?\\, rest::binary>>})

  @compile {:inline, append_prefix: 4, append_prefix_byte: 5, swar_safe7: 1}
  defp append_prefix(acc, _orig, _start, 0), do: acc

  defp append_prefix(acc, orig, start, len),
    do: <<acc::binary, binary_part(orig, start, len)::binary>>

  defp append_prefix_byte(acc, _orig, _start, 0, byte), do: <<acc::binary, byte>>

  defp append_prefix_byte(acc, orig, start, len, byte),
    do: <<acc::binary, binary_part(orig, start, len)::binary, byte>>

  defp swar_safe7(w) do
    w_low = w &&& @low7

    ((w_low + @add60_7 &&& bxor(w_low, @quot7) + @low7 &&& bxor(w_low, @bslh7) + @low7) ||| w) &&&
      @high7
  end

  defp scan_esc_low_surr(<<?\\, ?u, e, f, g, h, rest::binary>>, orig, pos, acc, high) do
    low = decode_hex4(e, f, g, h)

    cond do
      low < 0 ->
        throw_bad_hex4(e, f, g, h, rest)

      low >= 0xDC00 and low <= 0xDFFF ->
        cp_val = 0x10000 + ((high &&& 0x3FF) <<< 10) + (low &&& 0x3FF)
        scan_esc_scan(rest, orig, pos + 6, 0, <<acc::binary, cp_val::utf8>>)

      true ->
        throw({:unexpected_token, <<?\\, ?u, e, f, g, h, rest::binary>>})
    end
  end

  defp scan_esc_low_surr(<<?\\, ?u, rest::binary>>, _orig, _pos, _acc, _high),
    do: throw_truncated_hex(rest)

  defp scan_esc_low_surr(<<>>, _orig, _pos, _acc, _high), do: throw(:unexpected_end_of_buffer)

  defp scan_esc_low_surr(<<?\\>>, _orig, _pos, _acc, _high),
    do: throw(:unexpected_end_of_buffer)

  defp scan_esc_low_surr(rest, _orig, _pos, _acc, _high), do: throw({:unexpected_token, rest})

  defp scan_esc_scan(<<?\\, ?u, a, b, c, d, rest::binary>>, orig, pos, 0, acc) do
    code = decode_hex4(a, b, c, d)

    cond do
      code < 0 ->
        throw_bad_hex4(a, b, c, d, rest)

      (code &&& 0xF800) != 0xD800 ->
        scan_u_more(rest, orig, pos + 6, acc, code)

      code <= 0xDBFF ->
        scan_esc_low_surr(rest, orig, pos + 6, acc, code)

      true ->
        throw({:unexpected_token, <<a, b, c, d, rest::binary>>})
    end
  end

  defp scan_esc_scan(<<?\\, rest::binary>>, orig, pos, 0, acc),
    do: scan_esc_bs(rest, orig, pos, 0, acc)

  defp scan_esc_scan(<<?", rest::binary>>, _orig, pos, 0, acc),
    do: {acc, rest, pos + 1}

  defp scan_esc_scan(bin, orig, start, len, acc),
    do: scan_esc_chunk(bin, orig, start, len, acc)

  defp scan_u_more(<<?\\, ?u, a2, b2, c2, d2, rest2::binary>> = r1, orig, pos, acc, c1) do
    v2 = decode_hex4(a2, b2, c2, d2)

    if v2 >= 0 and (v2 &&& 0xF800) != 0xD800 do
      scan_u_tail(rest2, orig, pos + 6, acc, c1, v2)
    else
      scan_esc_scan(r1, orig, pos, 0, <<acc::binary, c1::utf8>>)
    end
  end

  defp scan_u_more(rest, orig, pos, acc, c1),
    do: scan_esc_scan(rest, orig, pos, 0, <<acc::binary, c1::utf8>>)

  defp scan_u_tail(
         <<?\\, ?u, a3, b3, c3, d3, ?\\, ?u, a4, b4, c4, d4, rest4::binary>> = r2,
         orig,
         pos,
         acc,
         c1,
         c2
       ) do
    v3 = decode_hex4(a3, b3, c3, d3)
    v4 = decode_hex4(a4, b4, c4, d4)

    if v3 >= 0 and v4 >= 0 and (v3 &&& 0xF800) != 0xD800 and (v4 &&& 0xF800) != 0xD800 do
      scan_esc_scan(
        rest4,
        orig,
        pos + 12,
        0,
        <<acc::binary, c1::utf8, c2::utf8, v3::utf8, v4::utf8>>
      )
    else
      scan_esc_scan(r2, orig, pos, 0, <<acc::binary, c1::utf8, c2::utf8>>)
    end
  end

  defp scan_u_tail(<<?\\, ?u, a3, b3, c3, d3, rest3::binary>> = r2, orig, pos, acc, c1, c2) do
    v3 = decode_hex4(a3, b3, c3, d3)

    if v3 >= 0 and (v3 &&& 0xF800) != 0xD800 do
      scan_esc_scan(rest3, orig, pos + 6, 0, <<acc::binary, c1::utf8, c2::utf8, v3::utf8>>)
    else
      scan_esc_scan(r2, orig, pos, 0, <<acc::binary, c1::utf8, c2::utf8>>)
    end
  end

  defp scan_u_tail(rest, orig, pos, acc, c1, c2),
    do: scan_esc_scan(rest, orig, pos, 0, <<acc::binary, c1::utf8, c2::utf8>>)

  defp scan_esc_chunk(<<w::56, rest::binary>> = bin, orig, start, len, acc) do
    if swar_safe7(w) == @high7 do
      scan_esc_chunk14(rest, orig, start, len + 7, acc)
    else
      scan_esc_tail(bin, orig, start, len, acc)
    end
  end

  defp scan_esc_chunk(bin, orig, start, len, acc), do: scan_esc_tail(bin, orig, start, len, acc)

  defp scan_esc_chunk14(<<w1::56, w2::56, rest::binary>> = bin, orig, start, len, acc) do
    if (swar_safe7(w1) &&& swar_safe7(w2)) == @high7 do
      scan_esc_chunk14(rest, orig, start, len + 14, acc)
    else
      scan_esc_chunk7(bin, orig, start, len, acc)
    end
  end

  defp scan_esc_chunk14(bin, orig, start, len, acc),
    do: scan_esc_chunk7(bin, orig, start, len, acc)

  defp scan_esc_chunk7(<<w::56, rest::binary>> = bin, orig, start, len, acc) do
    if swar_safe7(w) == @high7 do
      scan_esc_chunk7(rest, orig, start, len + 7, acc)
    else
      scan_esc_tail(bin, orig, start, len, acc)
    end
  end

  defp scan_esc_chunk7(bin, orig, start, len, acc), do: scan_esc_tail(bin, orig, start, len, acc)

  defp scan_esc_tail(<<c, rest::binary>>, orig, start, len, acc)
       when c >= 0x20 and c != ?" and c != ?\\,
       do: scan_esc_tail(rest, orig, start, len + 1, acc)

  defp scan_esc_tail(<<?", rest::binary>>, orig, start, len, acc),
    do: {<<acc::binary, binary_part(orig, start, len)::binary>>, rest, start + len + 1}

  defp scan_esc_tail(<<?\\, rest::binary>>, orig, start, len, acc),
    do: scan_esc_bs(rest, orig, start, len, acc)

  defp scan_esc_tail(<<>>, _orig, _start, _len, _acc), do: throw(:unexpected_end_of_buffer)
  defp scan_esc_tail(other, _orig, _start, _len, _acc), do: throw({:unexpected_token, other})

  @compile {:inline, decode_hex4: 4}
  defp decode_hex4(a, b, c, d)
       when a in ?0..?f and b in ?0..?f and c in ?0..?f and d in ?0..?f do
    v1 = elem(@hex_lut, a - ?0)
    v2 = elem(@hex_lut, b - ?0)
    v3 = elem(@hex_lut, c - ?0)
    v4 = elem(@hex_lut, d - ?0)

    if (v1 ||| v2 ||| v3 ||| v4) >= 0,
      do: v1 <<< 12 ||| v2 <<< 8 ||| v3 <<< 4 ||| v4,
      else: -1
  end

  defp decode_hex4(_a, _b, _c, _d), do: -1

  defp throw_bad_hex4(a, b, c, d, rest) do
    cond do
      hex_nibble(a) < 0 -> throw({:unexpected_token, <<a, b, c, d, rest::binary>>})
      hex_nibble(b) < 0 -> throw({:unexpected_token, <<b, c, d, rest::binary>>})
      hex_nibble(c) < 0 -> throw({:unexpected_token, <<c, d, rest::binary>>})
      true -> throw({:unexpected_token, <<d, rest::binary>>})
    end
  end

  defp hex_nibble(c) when c in ?0..?f, do: elem(@hex_lut, c - ?0)
  defp hex_nibble(_c), do: -1

  defp throw_truncated_hex(<<>>), do: throw(:unexpected_end_of_buffer)

  defp throw_truncated_hex(<<c, rest::binary>> = bin) do
    if hex_nibble(c) < 0, do: throw({:unexpected_token, bin}), else: throw_truncated_hex(rest)
  end
end
