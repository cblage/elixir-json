defmodule ExJSON.Parser.String do
  @moduledoc """
  Implements a JSON String Parser for Bitstring values
  """

  import Bitwise
  import ExJSON.Parser.SWAR

  alias ExJSON.Parser

  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @add60_7 0x60606060606060
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C
  @flip2_7 0x02020202020202
  @add5f_7 0x5F5F5F5F5F5F5F
  @sl_shift 29
  @sl_mask 0x1FFFFFFF
  @sl_limit 0x20000000
  @seg_limit 0x8000000
  @seg_mask27 0x7FFFFFF
  @seg_esc_lit {"\n\n", "\n", "\"", "\\", "/", "\t", "\r", "\b", "\f"}
  @byte_bins List.to_tuple(for b <- 0..255, do: <<b>>)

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

  @doc false
  def scan_utf8(<<bin::binary>>, orig, start, len) do
    scan_utf8_chunk(bin, orig, start, len, start + len)
  end

  @doc false
  def scan_escaped(<<rest::binary>>, orig, start, len) do
    scan_esc_bs(rest, orig, start, len, <<>>, false)
  end

  @doc false
  def scan_escaped_acc(<<rest::binary>>, orig, start, len, acc) do
    scan_esc_bs(rest, orig, start, len, acc, false)
  end

  @doc false
  def scan_escaped_scan(<<rest::binary>>, orig, pos, acc) do
    scan_esc_scan(rest, orig, pos, 0, acc, false)
  end

  @doc false
  def scan_escaped_utf8(<<bin::binary>>, orig, start, len, acc) do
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
        base = flush_segs(acc, orig)

        if len == 0 do
          scan_u_more(rest, orig, start + 6, base, code, utf8?)
        else
          scan_u_prefix_more(rest, orig, start, len, base, code, utf8?)
        end

      code <= 0xDBFF ->
        acc2 = append_prefix(flush_segs(acc, orig), orig, start, len)
        scan_esc_low_surr(rest, orig, start + len + 6, acc2, code, utf8?)

      true ->
        throw({:unexpected_token, <<a, b, c, d, rest::binary>>})
    end
  end

  defp scan_esc_bs(<<?n, ?\\, ?n, rest::binary>>, orig, start, len, acc, utf8?),
    do: push_esc_seg(rest, orig, start, len, 4, 0, acc, utf8?)

  defp scan_esc_bs(<<?n, rest::binary>>, orig, start, len, acc, utf8?),
    do: push_esc_seg(rest, orig, start, len, 2, 1, acc, utf8?)

  defp scan_esc_bs(<<?", rest::binary>>, orig, start, len, acc, utf8?),
    do: push_esc_seg(rest, orig, start, len, 2, 2, acc, utf8?)

  defp scan_esc_bs(<<?\\, rest::binary>>, orig, start, len, acc, utf8?),
    do: push_esc_seg(rest, orig, start, len, 2, 3, acc, utf8?)

  defp scan_esc_bs(<<?/, rest::binary>>, orig, start, len, acc, utf8?),
    do: push_esc_seg(rest, orig, start, len, 2, 4, acc, utf8?)

  defp scan_esc_bs(<<?t, rest::binary>>, orig, start, len, acc, utf8?),
    do: push_esc_seg(rest, orig, start, len, 2, 5, acc, utf8?)

  defp scan_esc_bs(<<?r, rest::binary>>, orig, start, len, acc, utf8?),
    do: push_esc_seg(rest, orig, start, len, 2, 6, acc, utf8?)

  defp scan_esc_bs(<<?b, rest::binary>>, orig, start, len, acc, utf8?),
    do: push_esc_seg(rest, orig, start, len, 2, 7, acc, utf8?)

  defp scan_esc_bs(<<?f, rest::binary>>, orig, start, len, acc, utf8?),
    do: push_esc_seg(rest, orig, start, len, 2, 8, acc, utf8?)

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
        <<acc::binary, tail_p(orig, start, len)::binary, c1::utf8>>,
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
      <<acc::binary, tail_p(orig, start, len)::binary, c1::utf8>>,
      utf8?
    )
  end

  defp scan_u_prefix_tail(
         <<?\\, ?u, a3, b3, c3, d3, ?\\, ?u, a4, b4, c4, d4, ?\\, ?u, a5, b5, c5, d5, ?\\, ?u, a6,
           b6, c6, d6, ?\\, ?u, a7, b7, c7, d7, ?\\, ?u, a8, b8, c8, d8, rest8::binary>> = r2,
         orig,
         start,
         len,
         acc,
         pair,
         utf8?
       ) do
    v3 = bmp_hex4(a3, b3, c3, d3)
    v4 = bmp_hex4(a4, b4, c4, d4)
    v5 = bmp_hex4(a5, b5, c5, d5)
    v6 = bmp_hex4(a6, b6, c6, d6)
    v7 = bmp_hex4(a7, b7, c7, d7)
    v8 = bmp_hex4(a8, b8, c8, d8)

    if (v3 ||| v4 ||| v5 ||| v6 ||| v7 ||| v8) >= 0 do
      c1 = pair >>> 16
      c2 = pair &&& 0xFFFF

      scan_esc_scan(
        rest8,
        orig,
        start + len + 48,
        0,
        <<acc::binary, tail_p(orig, start, len)::binary, c1::utf8, c2::utf8, v3::utf8, v4::utf8,
          v5::utf8, v6::utf8, v7::utf8, v8::utf8>>,
        utf8?
      )
    else
      scan_u_prefix_tail4(r2, orig, start, len, acc, pair, utf8?)
    end
  end

  defp scan_u_prefix_tail(bin, orig, start, len, acc, pair, utf8?),
    do: scan_u_prefix_tail4(bin, orig, start, len, acc, pair, utf8?)

  defp scan_u_prefix_tail4(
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
        <<acc::binary, tail_p(orig, start, len)::binary, c1::utf8, c2::utf8, v3::utf8, v4::utf8>>,
        utf8?
      )
    else
      scan_esc_scan(
        r2,
        orig,
        start + len + 12,
        0,
        <<acc::binary, tail_p(orig, start, len)::binary, c1::utf8, c2::utf8>>,
        utf8?
      )
    end
  end

  defp scan_u_prefix_tail4(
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
        <<acc::binary, tail_p(orig, start, len)::binary, c1::utf8, c2::utf8, v3::utf8>>,
        utf8?
      )
    else
      scan_esc_scan(
        r2,
        orig,
        start + len + 12,
        0,
        <<acc::binary, tail_p(orig, start, len)::binary, c1::utf8, c2::utf8>>,
        utf8?
      )
    end
  end

  defp scan_u_prefix_tail4(rest, orig, start, len, acc, pair, utf8?) do
    c1 = pair >>> 16
    c2 = pair &&& 0xFFFF

    scan_esc_scan(
      rest,
      orig,
      start + len + 12,
      0,
      <<acc::binary, tail_p(orig, start, len)::binary, c1::utf8, c2::utf8>>,
      utf8?
    )
  end

  # Batch up to 8 simple escapes (< 128 MiB) as 58-bit packed fixnums over the base binary so
  # hot SWAR loops keep their 4-arg arity while cutting ProcBin append headers 8x.
  @compile {:inline,
            push_esc_seg: 8,
            flush_segs: 2,
            seg_e: 1,
            append_prefix: 4,
            swar_utf8_safe7: 1,
            swar_ascii_mask7: 1}
  defp push_esc_seg(rest, orig, start, len, adv, idx, acc, utf8?) do
    acc2 =
      if byte_size(orig) < @seg_limit do
        add_seg(acc, orig, start <<< 31 ||| len <<< 4 ||| idx)
      else
        append_seg_now(acc, orig, start, len, elem(@seg_esc_lit, idx))
      end

    scan_esc_scan(rest, orig, start + len + adv, 0, acc2, utf8?)
  end

  defp add_seg([f7, f6, f5, f4, f3, f2, f1 | base], orig, f8) when is_binary(base) do
    <<base::binary, seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary,
      seg_e(f2)::binary, seg_p(orig, f3)::binary, seg_e(f3)::binary, seg_p(orig, f4)::binary,
      seg_e(f4)::binary, seg_p(orig, f5)::binary, seg_e(f5)::binary, seg_p(orig, f6)::binary,
      seg_e(f6)::binary, seg_p(orig, f7)::binary, seg_e(f7)::binary, seg_p(orig, f8)::binary,
      seg_e(f8)::binary>>
  end

  defp add_seg(acc, _orig, f), do: [f | acc]

  defp flush_segs(base, _orig) when is_binary(base), do: base
  defp flush_segs(acc, orig), do: flush_segs_tail(acc, orig, 0, 0)

  defp flush_segs_tail(base, _orig, _s, 0) when is_binary(base), do: base

  defp flush_segs_tail(base, orig, s, l) when is_binary(base),
    do: <<base::binary, tail_p(orig, s, l)::binary>>

  defp flush_segs_tail([f1 | base], orig, s, l) when is_binary(base) do
    <<base::binary, seg_p(orig, f1)::binary, seg_e(f1)::binary, tail_p(orig, s, l)::binary>>
  end

  defp flush_segs_tail([f2, f1 | base], orig, s, l) when is_binary(base) do
    <<base::binary, seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary,
      seg_e(f2)::binary, tail_p(orig, s, l)::binary>>
  end

  defp flush_segs_tail([f3, f2, f1 | base], orig, s, l) when is_binary(base) do
    <<base::binary, seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary,
      seg_e(f2)::binary, seg_p(orig, f3)::binary, seg_e(f3)::binary, tail_p(orig, s, l)::binary>>
  end

  defp flush_segs_tail([f4, f3, f2, f1 | base], orig, s, l) when is_binary(base) do
    <<base::binary, seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary,
      seg_e(f2)::binary, seg_p(orig, f3)::binary, seg_e(f3)::binary, seg_p(orig, f4)::binary,
      seg_e(f4)::binary, tail_p(orig, s, l)::binary>>
  end

  defp flush_segs_tail([f5, f4, f3, f2, f1 | base], orig, s, l) when is_binary(base) do
    <<base::binary, seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary,
      seg_e(f2)::binary, seg_p(orig, f3)::binary, seg_e(f3)::binary, seg_p(orig, f4)::binary,
      seg_e(f4)::binary, seg_p(orig, f5)::binary, seg_e(f5)::binary, tail_p(orig, s, l)::binary>>
  end

  defp flush_segs_tail([f6, f5, f4, f3, f2, f1 | base], orig, s, l) when is_binary(base) do
    <<base::binary, seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary,
      seg_e(f2)::binary, seg_p(orig, f3)::binary, seg_e(f3)::binary, seg_p(orig, f4)::binary,
      seg_e(f4)::binary, seg_p(orig, f5)::binary, seg_e(f5)::binary, seg_p(orig, f6)::binary,
      seg_e(f6)::binary, tail_p(orig, s, l)::binary>>
  end

  defp flush_segs_tail([f7, f6, f5, f4, f3, f2, f1 | base], orig, s, l) do
    <<base::binary, seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary,
      seg_e(f2)::binary, seg_p(orig, f3)::binary, seg_e(f3)::binary, seg_p(orig, f4)::binary,
      seg_e(f4)::binary, seg_p(orig, f5)::binary, seg_e(f5)::binary, seg_p(orig, f6)::binary,
      seg_e(f6)::binary, seg_p(orig, f7)::binary, seg_e(f7)::binary, tail_p(orig, s, l)::binary>>
  end

  defp seg_p(orig, f) do
    case f >>> 4 &&& @seg_mask27 do
      0 -> <<>>
      1 -> elem(@byte_bins, :binary.at(orig, f >>> 31))
      len -> binary_part(orig, f >>> 31, len)
    end
  end

  defp tail_p(_orig, _s, 0), do: <<>>
  defp tail_p(orig, s, 1), do: elem(@byte_bins, :binary.at(orig, s))
  defp tail_p(orig, s, l), do: binary_part(orig, s, l)

  defp seg_e(f), do: elem(@seg_esc_lit, f &&& 0xF)

  defp append_seg_now(acc, _orig, _start, 0, esc), do: <<acc::binary, esc::binary>>

  defp append_seg_now(acc, orig, start, len, esc),
    do: <<acc::binary, binary_part(orig, start, len)::binary, esc::binary>>

  defp append_prefix(acc, _orig, _start, 0), do: acc

  defp append_prefix(acc, orig, start, len),
    do: <<acc::binary, tail_p(orig, start, len)::binary>>

  defp swar_utf8_safe7(w) do
    w_low = w &&& @low7

    ((bxor(w_low, @flip2_7) + @add5f_7 &&& bxor(w_low, @bslh7) + @low7) ||| w) &&& @high7
  end

  # For a byte b < 0x80, bxor(b, 2) is below 0x21 only when b is a control byte or `"`, so one add
  # checks both; the second term checks `\`. The lowest byte >= 0x80 of a word gets no carry and never
  # has the high bit set in both terms, so the mask also rejects every non-ASCII word.
  defp swar_ascii_mask7(w) do
    bxor(w, @flip2_7) + @add5f_7 &&& bxor(w, @bslh7) + @low7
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
        scan_u_more(rest, orig, pos + 6, flush_segs(acc, orig), code, utf8?)

      code <= 0xDBFF ->
        scan_esc_low_surr(rest, orig, pos + 6, flush_segs(acc, orig), code, utf8?)

      true ->
        throw({:unexpected_token, <<a, b, c, d, rest::binary>>})
    end
  end

  defp scan_esc_scan(<<?\\, rest::binary>>, orig, pos, 0, acc, utf8?),
    do: scan_esc_bs(rest, orig, pos, 0, acc, utf8?)

  defp scan_esc_scan(<<?", rest::binary>>, orig, pos, 0, acc, utf8?),
    do: finish_esc(flush_segs(acc, orig), rest, orig, pos + 1, utf8?)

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
    {flush_segs_tail(acc, orig, start, len), after_q, start + len + 1}
  end

  defp scan_esc_ascii14(<<w1::56, w2::56, rest::binary>> = bin, orig, sl, acc) do
    if (swar_ascii_mask7(w1) &&& swar_ascii_mask7(w2) &&& @high7) == @high7 do
      scan_esc_ascii28(rest, orig, sl + 14, acc)
    else
      scan_esc_ascii7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask, acc)
    end
  end

  defp scan_esc_ascii14(bin, orig, sl, acc),
    do: scan_esc_ascii7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask, acc)

  defp scan_esc_ascii28(<<w1::56, w2::56, w3::56, w4::56, rest::binary>> = bin, orig, sl, acc) do
    if (swar_ascii_mask7(w1) &&& swar_ascii_mask7(w2) &&&
          swar_ascii_mask7(w3) &&& swar_ascii_mask7(w4) &&& @high7) == @high7 do
      scan_esc_ascii28(rest, orig, sl + 28, acc)
    else
      scan_esc_ascii14_once(bin, orig, sl, acc)
    end
  end

  defp scan_esc_ascii28(bin, orig, sl, acc),
    do: scan_esc_ascii14_once(bin, orig, sl, acc)

  defp scan_esc_ascii14_once(<<w1::56, w2::56, rest::binary>> = bin, orig, sl, acc) do
    if (swar_ascii_mask7(w1) &&& swar_ascii_mask7(w2) &&& @high7) == @high7 do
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
    do: {flush_segs_tail(acc, orig, start, len), rest, start + len + 1}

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
    finish_esc(flush_segs_tail(acc, orig, start, len), rest, orig, start + len + 1, true)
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
