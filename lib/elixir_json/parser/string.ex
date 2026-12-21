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
  @sl_shift 29
  @sl_mask 0x1FFFFFFF
  @sl_limit 0x20000000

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
  def scan_utf8(bin, orig, start, len) do
    scan_utf8_chunk(bin, orig, start, len, start + len)
  end

  @doc false
  def scan_escaped(rest, orig, start, len) do
    scan_esc_bs(rest, orig, start, len, <<>>, false)
  end

  @doc false
  def scan_escaped_acc(rest, orig, start, len, acc) do
    scan_esc_bs(rest, orig, start, len, acc, false)
  end

  @doc false
  def scan_escaped_scan(rest, orig, pos, acc) do
    scan_esc_scan(rest, orig, pos, 0, acc, false)
  end

  @doc false
  def scan_escaped_utf8(bin, orig, start, len, acc) do
    scan_esc_utf8(bin, orig, start, len, acc)
  end

  # Unrolled 14/28-byte SWAR loops pack {start, len} into one fixnum (29 bits each, < 512 MiB)
  # so the 4-argument inner loops keep their match context and SWAR words in JIT X registers.
  defp scan_utf8_chunk(<<w::56, rest::binary>> = bin, orig, start, len, utf8_from) do
    if swar_utf8_safe7(w) == @high7 do
      if byte_size(orig) < @sl_limit do
        scan_utf8_chunk14(rest, orig, start <<< @sl_shift ||| len + 7, utf8_from)
      else
        scan_utf8_chunk7(rest, orig, start, len + 7, utf8_from)
      end
    else
      scan_utf8_tail(bin, orig, start, len, utf8_from)
    end
  end

  defp scan_utf8_chunk(bin, orig, start, len, utf8_from),
    do: scan_utf8_tail(bin, orig, start, len, utf8_from)

  defp scan_utf8_chunk14(<<w1::56, w2::56, rest::binary>> = bin, orig, sl, utf8_from) do
    if (swar_utf8_safe7(w1) &&& swar_utf8_safe7(w2)) == @high7 do
      scan_utf8_chunk14(rest, orig, sl + 14, utf8_from)
    else
      scan_utf8_chunk7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask, utf8_from)
    end
  end

  defp scan_utf8_chunk14(bin, orig, sl, utf8_from),
    do: scan_utf8_chunk7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask, utf8_from)

  defp scan_utf8_chunk7(<<w::56, rest::binary>> = bin, orig, start, len, utf8_from) do
    if swar_utf8_safe7(w) == @high7 do
      scan_utf8_chunk7(rest, orig, start, len + 7, utf8_from)
    else
      scan_utf8_tail(bin, orig, start, len, utf8_from)
    end
  end

  defp scan_utf8_chunk7(bin, orig, start, len, utf8_from),
    do: scan_utf8_tail(bin, orig, start, len, utf8_from)

  defp scan_utf8_tail(<<c, rest::binary>>, orig, start, len, utf8_from)
       when c >= 0x20 and c != ?" and c != ?\\,
       do: scan_utf8_tail(rest, orig, start, len + 1, utf8_from)

  defp scan_utf8_tail(<<?", rest::binary>>, orig, start, len, utf8_from) do
    check_utf8_slice!(orig, utf8_from, start + len - utf8_from)
    {binary_part(orig, start, len), rest, start + len + 1}
  end

  defp scan_utf8_tail(<<?\\, rest::binary>>, orig, start, len, utf8_from) do
    check_utf8_slice!(orig, utf8_from, start + len - utf8_from)
    scan_esc_bs(rest, orig, start, len, <<>>, true)
  end

  defp scan_utf8_tail(<<>>, _orig, _start, _len, _utf8_from),
    do: throw(:unexpected_end_of_buffer)

  defp scan_utf8_tail(other, _orig, _start, _len, _utf8_from),
    do: throw({:unexpected_token, other})

  defp check_utf8_slice!(orig, from, len) do
    slice = binary_part(orig, from, len)

    case :unicode.characters_to_binary(slice) do
      ^slice ->
        :ok

      {:error, valid, _} ->
        bad_pos = from + byte_size(valid)
        throw({:unexpected_token, binary_part(orig, bad_pos, byte_size(orig) - bad_pos)})

      {:incomplete, valid, _} ->
        bad_pos = from + byte_size(valid)
        throw({:unexpected_token, binary_part(orig, bad_pos, byte_size(orig) - bad_pos)})
    end
  end

  defp scan_esc_bs(<<?u, a, b, c, d, rest::binary>>, orig, start, len, acc, utf8?) do
    code = decode_hex4(a, b, c, d)

    cond do
      code < 0 ->
        throw_bad_hex4(a, b, c, d, rest)

      (code &&& 0xF800) != 0xD800 ->
        if len == 0 do
          scan_u_more(rest, orig, start + 6, acc, code, utf8?)
        else
          scan_u_prefix_more(rest, orig, start, len, acc, code, utf8?)
        end

      code <= 0xDBFF ->
        acc2 = append_prefix(acc, orig, start, len)
        scan_esc_low_surr(rest, orig, start + len + 6, acc2, code, utf8?)

      true ->
        throw({:unexpected_token, <<a, b, c, d, rest::binary>>})
    end
  end

  defp scan_esc_bs(<<?n, ?\\, ?n, rest::binary>>, orig, start, len, acc, utf8?) do
    acc2 =
      if len == 0 do
        <<acc::binary, ?\n, ?\n>>
      else
        <<acc::binary, binary_part(orig, start, len)::binary, ?\n, ?\n>>
      end

    scan_esc_scan(rest, orig, start + len + 4, 0, acc2, utf8?)
  end

  defp scan_esc_bs(<<?n, rest::binary>>, orig, start, len, acc, utf8?) do
    acc2 = append_prefix_byte(acc, orig, start, len, ?\n)
    scan_esc_scan(rest, orig, start + len + 2, 0, acc2, utf8?)
  end

  defp scan_esc_bs(<<?", rest::binary>>, orig, start, len, acc, utf8?) do
    acc2 = append_prefix_byte(acc, orig, start, len, ?")
    scan_esc_scan(rest, orig, start + len + 2, 0, acc2, utf8?)
  end

  defp scan_esc_bs(<<?\\, rest::binary>>, orig, start, len, acc, utf8?) do
    acc2 = append_prefix_byte(acc, orig, start, len, ?\\)
    scan_esc_scan(rest, orig, start + len + 2, 0, acc2, utf8?)
  end

  defp scan_esc_bs(<<?/, rest::binary>>, orig, start, len, acc, utf8?) do
    acc2 = append_prefix_byte(acc, orig, start, len, ?/)
    scan_esc_scan(rest, orig, start + len + 2, 0, acc2, utf8?)
  end

  defp scan_esc_bs(<<?b, rest::binary>>, orig, start, len, acc, utf8?) do
    acc2 = append_prefix_byte(acc, orig, start, len, ?\b)
    scan_esc_scan(rest, orig, start + len + 2, 0, acc2, utf8?)
  end

  defp scan_esc_bs(<<?f, rest::binary>>, orig, start, len, acc, utf8?) do
    acc2 = append_prefix_byte(acc, orig, start, len, ?\f)
    scan_esc_scan(rest, orig, start + len + 2, 0, acc2, utf8?)
  end

  defp scan_esc_bs(<<?r, rest::binary>>, orig, start, len, acc, utf8?) do
    acc2 = append_prefix_byte(acc, orig, start, len, ?\r)
    scan_esc_scan(rest, orig, start + len + 2, 0, acc2, utf8?)
  end

  defp scan_esc_bs(<<?t, rest::binary>>, orig, start, len, acc, utf8?) do
    acc2 = append_prefix_byte(acc, orig, start, len, ?\t)
    scan_esc_scan(rest, orig, start + len + 2, 0, acc2, utf8?)
  end

  defp scan_esc_bs(<<?u, rest::binary>>, _orig, _start, _len, _acc, _utf8?),
    do: throw_truncated_hex(rest)

  defp scan_esc_bs(<<>>, _orig, _start, _len, _acc, _utf8?),
    do: throw(:unexpected_end_of_buffer)

  defp scan_esc_bs(rest, _orig, _start, _len, _acc, _utf8?),
    do: throw({:unexpected_token, <<?\\, rest::binary>>})

  defp scan_u_prefix_more(
         <<?\\, ?u, a2, b2, c2, d2, rest2::binary>> = r1,
         orig,
         start,
         len,
         acc,
         c1,
         utf8?
       ) do
    v2 = decode_hex4(a2, b2, c2, d2)

    if v2 >= 0 and (v2 &&& 0xF800) != 0xD800 do
      scan_u_prefix_tail(rest2, orig, start, len, acc, c1 <<< 16 ||| v2, utf8?)
    else
      scan_esc_scan(
        r1,
        orig,
        start + len + 6,
        0,
        <<acc::binary, binary_part(orig, start, len)::binary, c1::utf8>>,
        utf8?
      )
    end
  end

  defp scan_u_prefix_more(rest, orig, start, len, acc, c1, utf8?) do
    scan_esc_scan(
      rest,
      orig,
      start + len + 6,
      0,
      <<acc::binary, binary_part(orig, start, len)::binary, c1::utf8>>,
      utf8?
    )
  end

  defp scan_u_prefix_tail(
         <<?\\, ?u, a3, b3, c3, d3, ?\\, ?u, a4, b4, c4, d4, rest4::binary>> = r2,
         orig,
         start,
         len,
         acc,
         pair,
         utf8?
       ) do
    c1 = pair >>> 16
    c2 = pair &&& 0xFFFF
    v3 = bmp_hex4(a3, b3, c3, d3)
    v4 = bmp_hex4(a4, b4, c4, d4)

    if (v3 ||| v4) >= 0 do
      scan_esc_scan(
        rest4,
        orig,
        start + len + 24,
        0,
        <<acc::binary, binary_part(orig, start, len)::binary, c1::utf8, c2::utf8, v3::utf8,
          v4::utf8>>,
        utf8?
      )
    else
      scan_esc_scan(
        r2,
        orig,
        start + len + 12,
        0,
        <<acc::binary, binary_part(orig, start, len)::binary, c1::utf8, c2::utf8>>,
        utf8?
      )
    end
  end

  defp scan_u_prefix_tail(
         <<?\\, ?u, a3, b3, c3, d3, rest3::binary>> = r2,
         orig,
         start,
         len,
         acc,
         pair,
         utf8?
       ) do
    c1 = pair >>> 16
    c2 = pair &&& 0xFFFF
    v3 = bmp_hex4(a3, b3, c3, d3)

    if v3 >= 0 do
      scan_esc_scan(
        rest3,
        orig,
        start + len + 18,
        0,
        <<acc::binary, binary_part(orig, start, len)::binary, c1::utf8, c2::utf8, v3::utf8>>,
        utf8?
      )
    else
      scan_esc_scan(
        r2,
        orig,
        start + len + 12,
        0,
        <<acc::binary, binary_part(orig, start, len)::binary, c1::utf8, c2::utf8>>,
        utf8?
      )
    end
  end

  defp scan_u_prefix_tail(rest, orig, start, len, acc, pair, utf8?) do
    c1 = pair >>> 16
    c2 = pair &&& 0xFFFF

    scan_esc_scan(
      rest,
      orig,
      start + len + 12,
      0,
      <<acc::binary, binary_part(orig, start, len)::binary, c1::utf8, c2::utf8>>,
      utf8?
    )
  end

  @compile {:inline,
            append_prefix: 4, append_prefix_byte: 5, swar_utf8_safe7: 1, swar_ascii_mask7: 1}
  defp append_prefix(acc, _orig, _start, 0), do: acc

  defp append_prefix(acc, orig, start, len),
    do: <<acc::binary, binary_part(orig, start, len)::binary>>

  defp append_prefix_byte(acc, _orig, _start, 0, byte), do: <<acc::binary, byte>>

  defp append_prefix_byte(acc, orig, start, len, byte),
    do: <<acc::binary, binary_part(orig, start, len)::binary, byte>>

  defp swar_utf8_safe7(w) do
    w_low = w &&& @low7

    ((w_low + @add60_7 &&& bxor(w_low, @quot7) + @low7 &&& bxor(w_low, @bslh7) + @low7) ||| w) &&&
      @high7
  end

  defp swar_ascii_mask7(w) do
    w + @add60_7 &&& bxor(w, @quot7) + @low7 &&& bxor(w, @bslh7) + @low7
  end

  defp scan_esc_low_surr(<<?\\, ?u, e, f, g, h, rest::binary>>, orig, pos, acc, high, utf8?) do
    low = decode_hex4(e, f, g, h)

    cond do
      low < 0 ->
        throw_bad_hex4(e, f, g, h, rest)

      low >= 0xDC00 and low <= 0xDFFF ->
        cp_val = 0x10000 + ((high &&& 0x3FF) <<< 10) + (low &&& 0x3FF)
        scan_esc_scan(rest, orig, pos + 6, 0, <<acc::binary, cp_val::utf8>>, utf8?)

      true ->
        throw({:unexpected_token, <<?\\, ?u, e, f, g, h, rest::binary>>})
    end
  end

  defp scan_esc_low_surr(<<?\\, ?u, rest::binary>>, _orig, _pos, _acc, _high, _utf8?),
    do: throw_truncated_hex(rest)

  defp scan_esc_low_surr(<<>>, _orig, _pos, _acc, _high, _utf8?),
    do: throw(:unexpected_end_of_buffer)

  defp scan_esc_low_surr(<<?\\>>, _orig, _pos, _acc, _high, _utf8?),
    do: throw(:unexpected_end_of_buffer)

  defp scan_esc_low_surr(rest, _orig, _pos, _acc, _high, _utf8?),
    do: throw({:unexpected_token, rest})

  defp scan_esc_scan(<<?\\, ?u, a, b, c, d, rest::binary>>, orig, pos, 0, acc, utf8?) do
    code = decode_hex4(a, b, c, d)

    cond do
      code < 0 ->
        throw_bad_hex4(a, b, c, d, rest)

      (code &&& 0xF800) != 0xD800 ->
        scan_u_more(rest, orig, pos + 6, acc, code, utf8?)

      code <= 0xDBFF ->
        scan_esc_low_surr(rest, orig, pos + 6, acc, code, utf8?)

      true ->
        throw({:unexpected_token, <<a, b, c, d, rest::binary>>})
    end
  end

  defp scan_esc_scan(<<?\\, rest::binary>>, orig, pos, 0, acc, utf8?),
    do: scan_esc_bs(rest, orig, pos, 0, acc, utf8?)

  defp scan_esc_scan(<<?", rest::binary>>, orig, pos, 0, acc, utf8?),
    do: finish_esc(acc, rest, orig, pos + 1, utf8?)

  defp scan_esc_scan(bin, orig, start, len, acc, false),
    do: scan_esc_ascii(bin, orig, start, len, acc)

  defp scan_esc_scan(bin, orig, start, len, acc, true),
    do: scan_esc_utf8(bin, orig, start, len, acc)

  defp scan_u_more(<<?\\, ?u, a2, b2, c2, d2, rest2::binary>> = r1, orig, pos, acc, c1, utf8?) do
    v2 = decode_hex4(a2, b2, c2, d2)

    if v2 >= 0 and (v2 &&& 0xF800) != 0xD800 do
      scan_u_tail(rest2, orig, pos + 6, acc, c1, v2, utf8?)
    else
      scan_esc_scan(r1, orig, pos, 0, <<acc::binary, c1::utf8>>, utf8?)
    end
  end

  defp scan_u_more(rest, orig, pos, acc, c1, utf8?),
    do: scan_esc_scan(rest, orig, pos, 0, <<acc::binary, c1::utf8>>, utf8?)

  defp scan_u_tail(
         <<?\\, ?u, a3, b3, c3, d3, ?\\, ?u, a4, b4, c4, d4, ?\\, ?u, a5, b5, c5, d5, ?\\, ?u, a6,
           b6, c6, d6, ?\\, ?u, a7, b7, c7, d7, ?\\, ?u, a8, b8, c8, d8, rest8::binary>> = r2,
         orig,
         pos,
         acc,
         c1,
         c2,
         utf8?
       ) do
    v3 = bmp_hex4(a3, b3, c3, d3)
    v4 = bmp_hex4(a4, b4, c4, d4)
    v5 = bmp_hex4(a5, b5, c5, d5)
    v6 = bmp_hex4(a6, b6, c6, d6)
    v7 = bmp_hex4(a7, b7, c7, d7)
    v8 = bmp_hex4(a8, b8, c8, d8)

    if (v3 ||| v4 ||| v5 ||| v6 ||| v7 ||| v8) >= 0 do
      scan_esc_scan(
        rest8,
        orig,
        pos + 36,
        0,
        <<acc::binary, c1::utf8, c2::utf8, v3::utf8, v4::utf8, v5::utf8, v6::utf8, v7::utf8,
          v8::utf8>>,
        utf8?
      )
    else
      scan_u_tail4(r2, orig, pos, acc, c1, c2, utf8?)
    end
  end

  defp scan_u_tail(bin, orig, pos, acc, c1, c2, utf8?),
    do: scan_u_tail4(bin, orig, pos, acc, c1, c2, utf8?)

  defp scan_u_tail4(
         <<?\\, ?u, a3, b3, c3, d3, ?\\, ?u, a4, b4, c4, d4, rest4::binary>> = r2,
         orig,
         pos,
         acc,
         c1,
         c2,
         utf8?
       ) do
    v3 = bmp_hex4(a3, b3, c3, d3)
    v4 = bmp_hex4(a4, b4, c4, d4)

    if (v3 ||| v4) >= 0 do
      scan_esc_scan(
        rest4,
        orig,
        pos + 12,
        0,
        <<acc::binary, c1::utf8, c2::utf8, v3::utf8, v4::utf8>>,
        utf8?
      )
    else
      scan_esc_scan(r2, orig, pos, 0, <<acc::binary, c1::utf8, c2::utf8>>, utf8?)
    end
  end

  defp scan_u_tail4(
         <<?\\, ?u, a3, b3, c3, d3, rest3::binary>> = r2,
         orig,
         pos,
         acc,
         c1,
         c2,
         utf8?
       ) do
    v3 = bmp_hex4(a3, b3, c3, d3)

    if v3 >= 0 do
      scan_esc_scan(
        rest3,
        orig,
        pos + 6,
        0,
        <<acc::binary, c1::utf8, c2::utf8, v3::utf8>>,
        utf8?
      )
    else
      scan_esc_scan(r2, orig, pos, 0, <<acc::binary, c1::utf8, c2::utf8>>, utf8?)
    end
  end

  defp scan_u_tail4(rest, orig, pos, acc, c1, c2, utf8?),
    do: scan_esc_scan(rest, orig, pos, 0, <<acc::binary, c1::utf8, c2::utf8>>, utf8?)

  # Total `case` arms avoid implicit badmatch clauses so BEAM keeps the match context live.
  defmacrop skip_hit(bin, bits, fun, orig, start, len, extra) do
    after_hit = Macro.unique_var(:after_hit, __MODULE__)
    call = {fun, [], [after_hit, orig, start, len | extra]}

    quote do
      case unquote(bin) do
        <<_::unquote(bits), unquote(after_hit)::binary>> -> unquote(call)
        _ -> throw(:unexpected_end_of_buffer)
      end
    end
  end

  defmacrop dispatch_hit(bin, ok, fun, orig, start, len, extra) do
    quote do
      if unquote(ok) < 0x80808080000000 do
        dispatch_hit_lo(
          unquote(bin),
          unquote(ok),
          unquote(fun),
          unquote(orig),
          unquote(start),
          unquote(len),
          unquote(extra)
        )
      else
        dispatch_hit_hi(
          unquote(bin),
          unquote(ok),
          unquote(fun),
          unquote(orig),
          unquote(start),
          unquote(len),
          unquote(extra)
        )
      end
    end
  end

  defmacrop dispatch_hit_lo(bin, ok, fun, orig, start, len, extra) do
    quote do
      cond do
        unquote(ok) < 0x80000000000000 ->
          skip_hit(
            unquote(bin),
            8,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len),
            unquote(extra)
          )

        unquote(ok) < 0x80800000000000 ->
          skip_hit(
            unquote(bin),
            16,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 1,
            unquote(extra)
          )

        unquote(ok) < 0x80808000000000 ->
          skip_hit(
            unquote(bin),
            24,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 2,
            unquote(extra)
          )

        true ->
          skip_hit(
            unquote(bin),
            32,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 3,
            unquote(extra)
          )
      end
    end
  end

  defmacrop dispatch_hit_hi(bin, ok, fun, orig, start, len, extra) do
    quote do
      cond do
        unquote(ok) < 0x80808080800000 ->
          skip_hit(
            unquote(bin),
            40,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 4,
            unquote(extra)
          )

        unquote(ok) < 0x80808080808000 ->
          skip_hit(
            unquote(bin),
            48,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 5,
            unquote(extra)
          )

        true ->
          skip_hit(
            unquote(bin),
            56,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 6,
            unquote(extra)
          )
      end
    end
  end

  defp scan_esc_ascii(<<w::56, rest::binary>> = bin, orig, start, len, acc) do
    if (w &&& @high7) == 0 do
      ok_c = w + @add60_7 &&& @high7
      ok_q = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (ok_c &&& ok_q &&& ok_b) == @high7 ->
          scan_esc_ascii_ramp(rest, orig, start, len + 7, acc)

        ok_b < ok_q and ok_b < ok_c ->
          dispatch_hit(bin, ok_b, :scan_esc_bs, orig, start, len, [acc, false])

        ok_q < ok_b and ok_q < ok_c ->
          dispatch_hit(bin, ok_q, :finish_esc_ascii_q, orig, start, len, [acc])

        true ->
          scan_esc_ascii_tail(bin, orig, start, len, acc)
      end
    else
      scan_esc_utf8(bin, orig, start, len, acc)
    end
  end

  defp scan_esc_ascii(bin, orig, start, len, acc),
    do: scan_esc_ascii_tail(bin, orig, start, len, acc)

  @compile {:inline, scan_esc_ascii_ramp: 5, finish_esc_ascii_q: 5}
  defp scan_esc_ascii_ramp(rest, orig, start, len, acc) do
    if byte_size(orig) < @sl_limit do
      scan_esc_ascii14(rest, orig, start <<< @sl_shift ||| len, acc)
    else
      scan_esc_ascii7(rest, orig, start, len, acc)
    end
  end

  defp finish_esc_ascii_q(after_q, orig, start, len, acc) do
    {<<acc::binary, binary_part(orig, start, len)::binary>>, after_q, start + len + 1}
  end

  defp scan_esc_ascii14(<<w1::56, w2::56, rest::binary>> = bin, orig, sl, acc) do
    if ((w1 ||| w2) &&& @high7) == 0 and
         (swar_ascii_mask7(w1) &&& swar_ascii_mask7(w2) &&& @high7) == @high7 do
      scan_esc_ascii28(rest, orig, sl + 14, acc)
    else
      scan_esc_ascii7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask, acc)
    end
  end

  defp scan_esc_ascii14(bin, orig, sl, acc),
    do: scan_esc_ascii7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask, acc)

  defp scan_esc_ascii28(<<w1::56, w2::56, w3::56, w4::56, rest::binary>> = bin, orig, sl, acc) do
    if ((w1 ||| w2 ||| w3 ||| w4) &&& @high7) == 0 and
         (swar_ascii_mask7(w1) &&& swar_ascii_mask7(w2) &&&
            swar_ascii_mask7(w3) &&& swar_ascii_mask7(w4) &&& @high7) == @high7 do
      scan_esc_ascii28(rest, orig, sl + 28, acc)
    else
      scan_esc_ascii14_once(bin, orig, sl, acc)
    end
  end

  defp scan_esc_ascii28(bin, orig, sl, acc),
    do: scan_esc_ascii14_once(bin, orig, sl, acc)

  defp scan_esc_ascii14_once(<<w1::56, w2::56, rest::binary>> = bin, orig, sl, acc) do
    if ((w1 ||| w2) &&& @high7) == 0 and
         (swar_ascii_mask7(w1) &&& swar_ascii_mask7(w2) &&& @high7) == @high7 do
      scan_esc_ascii7(rest, orig, sl >>> @sl_shift, (sl &&& @sl_mask) + 14, acc)
    else
      scan_esc_ascii7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask, acc)
    end
  end

  defp scan_esc_ascii14_once(bin, orig, sl, acc),
    do: scan_esc_ascii7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask, acc)

  defp scan_esc_ascii7(<<w::56, rest::binary>> = bin, orig, start, len, acc) do
    if (w &&& @high7) == 0 do
      ok_c = w + @add60_7 &&& @high7
      ok_q = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (ok_c &&& ok_q &&& ok_b) == @high7 ->
          scan_esc_ascii7(rest, orig, start, len + 7, acc)

        ok_b < ok_q and ok_b < ok_c ->
          dispatch_hit(bin, ok_b, :scan_esc_bs, orig, start, len, [acc, false])

        ok_q < ok_b and ok_q < ok_c ->
          dispatch_hit(bin, ok_q, :finish_esc_ascii_q, orig, start, len, [acc])

        true ->
          scan_esc_ascii_tail(bin, orig, start, len, acc)
      end
    else
      scan_esc_utf8(bin, orig, start, len, acc)
    end
  end

  defp scan_esc_ascii7(bin, orig, start, len, acc),
    do: scan_esc_ascii_tail(bin, orig, start, len, acc)

  defp scan_esc_ascii_tail(<<c, rest::binary>>, orig, start, len, acc)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_esc_ascii_tail(rest, orig, start, len + 1, acc)

  defp scan_esc_ascii_tail(<<?", rest::binary>>, orig, start, len, acc),
    do: {<<acc::binary, binary_part(orig, start, len)::binary>>, rest, start + len + 1}

  defp scan_esc_ascii_tail(<<?\\, rest::binary>>, orig, start, len, acc),
    do: scan_esc_bs(rest, orig, start, len, acc, false)

  defp scan_esc_ascii_tail(<<c, _::binary>> = bin, orig, start, len, acc) when c >= 0x80,
    do: scan_esc_utf8_tail(bin, orig, start, len, acc)

  defp scan_esc_ascii_tail(<<>>, _orig, _start, _len, _acc),
    do: throw(:unexpected_end_of_buffer)

  defp scan_esc_ascii_tail(other, _orig, _start, _len, _acc),
    do: throw({:unexpected_token, other})

  defp scan_esc_utf8(<<w::56, rest::binary>> = bin, orig, start, len, acc) do
    if swar_utf8_safe7(w) == @high7 do
      if byte_size(orig) < @sl_limit do
        scan_esc_utf8_14(rest, orig, start <<< @sl_shift ||| len + 7, acc)
      else
        scan_esc_utf8_7(rest, orig, start, len + 7, acc)
      end
    else
      scan_esc_utf8_tail(bin, orig, start, len, acc)
    end
  end

  defp scan_esc_utf8(bin, orig, start, len, acc),
    do: scan_esc_utf8_tail(bin, orig, start, len, acc)

  defp scan_esc_utf8_14(<<w1::56, w2::56, rest::binary>> = bin, orig, sl, acc) do
    if (swar_utf8_safe7(w1) &&& swar_utf8_safe7(w2)) == @high7 do
      scan_esc_utf8_14(rest, orig, sl + 14, acc)
    else
      scan_esc_utf8_7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask, acc)
    end
  end

  defp scan_esc_utf8_14(bin, orig, sl, acc),
    do: scan_esc_utf8_7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask, acc)

  defp scan_esc_utf8_7(<<w::56, rest::binary>> = bin, orig, start, len, acc) do
    if swar_utf8_safe7(w) == @high7 do
      scan_esc_utf8_7(rest, orig, start, len + 7, acc)
    else
      scan_esc_utf8_tail(bin, orig, start, len, acc)
    end
  end

  defp scan_esc_utf8_7(bin, orig, start, len, acc),
    do: scan_esc_utf8_tail(bin, orig, start, len, acc)

  defp scan_esc_utf8_tail(<<c, rest::binary>>, orig, start, len, acc)
       when c >= 0x20 and c != ?" and c != ?\\,
       do: scan_esc_utf8_tail(rest, orig, start, len + 1, acc)

  defp scan_esc_utf8_tail(<<?", rest::binary>>, orig, start, len, acc) do
    finish_esc(
      <<acc::binary, binary_part(orig, start, len)::binary>>,
      rest,
      orig,
      start + len + 1,
      true
    )
  end

  defp scan_esc_utf8_tail(<<?\\, rest::binary>>, orig, start, len, acc),
    do: scan_esc_bs(rest, orig, start, len, acc, true)

  defp scan_esc_utf8_tail(<<>>, _orig, _start, _len, _acc),
    do: throw(:unexpected_end_of_buffer)

  defp scan_esc_utf8_tail(other, _orig, _start, _len, _acc),
    do: throw({:unexpected_token, other})

  defp finish_esc(result, rest, _orig, end_pos, false), do: {result, rest, end_pos}

  defp finish_esc(result, rest, orig, end_pos, true) do
    case :unicode.characters_to_binary(result) do
      ^result ->
        {result, rest, end_pos}

      _ ->
        throw_invalid_utf8_in_orig(orig, end_pos)
    end
  end

  defp throw_invalid_utf8_in_orig(orig, end_pos) do
    case :unicode.characters_to_binary(binary_part(orig, 0, end_pos)) do
      {:error, valid, _} ->
        bad_pos = byte_size(valid)
        throw({:unexpected_token, binary_part(orig, bad_pos, byte_size(orig) - bad_pos)})

      {:incomplete, valid, _} ->
        bad_pos = byte_size(valid)
        throw({:unexpected_token, binary_part(orig, bad_pos, byte_size(orig) - bad_pos)})

      _ ->
        throw({:unexpected_token, binary_part(orig, end_pos - 1, byte_size(orig) - end_pos + 1)})
    end
  end

  @compile {:inline, decode_hex4: 4, bmp_hex4: 4}
  defp bmp_hex4(a, b, c, d) do
    v = decode_hex4(a, b, c, d)
    if v >= 0 and (v &&& 0xF800) != 0xD800, do: v, else: -1
  end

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
