defmodule ExJSON.Parser.Core do
  @moduledoc false
  @dialyzer :no_improper_lists

  import Bitwise
  import ExJSON.Parser.SWAR

  alias ExJSON.Parser.Number, as: NumberParser
  alias ExJSON.Parser.String, as: StringParser

  # Borrow-free 56-bit (7-byte) SWAR constants fit inside a 60-bit BEAM fixnum.
  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @add60_7 0x60606060606060
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C
  @flip2_7 0x02020202020202
  @add5f_7 0x5F5F5F5F5F5F5F
  @seg_limit 0x8000000
  @seg_mask27 0x7FFFFFF
  @seg_esc_lit {"/", "\n", "\"", "\\", "\t", "\r", "\b", "\f", "//"}

  # Exact IEEE 754 binary64 powers of 10 (10^0..10^22 are exact in binary64).
  @pow10 {1.0, 1.0e1, 1.0e2, 1.0e3, 1.0e4, 1.0e5, 1.0e6, 1.0e7, 1.0e8, 1.0e9, 1.0e10, 1.0e11,
          1.0e12, 1.0e13, 1.0e14, 1.0e15, 1.0e16, 1.0e17, 1.0e18, 1.0e19, 1.0e20, 1.0e21, 1.0e22}

  @compile {:inline,
            ret_val: 5,
            finish_map: 2,
            finish_arr: 1,
            finish_key_slice: 7,
            finish_obj_slice: 8,
            finish_arr_slice: 6,
            push_obj_seg: 8,
            seg_p: 2,
            seg_e: 1,
            build_obj_segs: 4}

  # Top-level entry wrappers start a match context once; nested containers push type-tagged
  # frames ([arr_acc | stack] for arrays, [count, key, obj_acc | stack] for objects) and
  # tail-call through inlined ret_val/5 so every internal function keeps bs_start_match4=[:resume].
  def parse_obj_start(<<rest::binary>>, orig, pos), do: obj_start(rest, orig, pos, [])
  def parse_arr_start(<<rest::binary>>, orig, pos), do: arr_start(rest, orig, pos, [])

  defp ret_val(rest, val, _orig, pos, []), do: {val, rest, pos}

  defp ret_val(rest, val, orig, pos, [arr_acc | stack]) when is_list(arr_acc),
    do: finish_arr_val(rest, orig, pos, [val | arr_acc], stack)

  defp ret_val(rest, val, orig, pos, [count, key, obj_acc | stack]),
    do: finish_obj_val(rest, orig, pos, [{key, val} | obj_acc], count + 1, stack)

  # Objects (track count to skip :lists.reverse when all keys are distinct)
  defp obj_start(<<?", rest::binary>>, orig, pos, stk),
    do: scan_str_key(rest, orig, pos + 1, 0, [], 0, stk)

  defp obj_start(<<?}, rest::binary>>, orig, pos, stk),
    do: ret_val(rest, %{}, orig, pos + 1, stk)

  defp obj_start(<<"\n    ", rest::binary>>, orig, pos, stk),
    do: parse_obj_start_ws(rest, orig, pos + 5, stk)

  defp obj_start(<<"\n  ", rest::binary>>, orig, pos, stk),
    do: parse_obj_start_ws(rest, orig, pos + 3, stk)

  defp obj_start(<<ws, rest::binary>>, orig, pos, stk) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_obj_start_ws(rest, orig, pos + 1, stk)

  defp obj_start(<<>>, _orig, _pos, _stk), do: throw(:unexpected_end_of_buffer)
  defp obj_start(other, _orig, _pos, _stk), do: throw({:unexpected_token, other})

  defp parse_obj_start_ws(<<?", rest::binary>>, orig, pos, stk),
    do: scan_str_key(rest, orig, pos + 1, 0, [], 0, stk)

  defp parse_obj_start_ws(<<" ", ?", rest::binary>>, orig, pos, stk),
    do: scan_str_key(rest, orig, pos + 2, 0, [], 0, stk)

  defp parse_obj_start_ws(<<"        ", rest::binary>>, orig, pos, stk),
    do: parse_obj_start_ws(rest, orig, pos + 8, stk)

  defp parse_obj_start_ws(<<"    ", rest::binary>>, orig, pos, stk),
    do: parse_obj_start_ws(rest, orig, pos + 4, stk)

  defp parse_obj_start_ws(<<"  ", rest::binary>>, orig, pos, stk),
    do: parse_obj_start_ws(rest, orig, pos + 2, stk)

  defp parse_obj_start_ws(<<ws, rest::binary>>, orig, pos, stk) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_obj_start_ws(rest, orig, pos + 1, stk)

  defp parse_obj_start_ws(<<?}, rest::binary>>, orig, pos, stk),
    do: ret_val(rest, %{}, orig, pos + 1, stk)

  defp parse_obj_start_ws(<<>>, _orig, _pos, _stk), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_start_ws(other, _orig, _pos, _stk), do: throw({:unexpected_token, other})

  defp parse_obj_next_key(<<?", rest::binary>>, orig, pos, acc, cnt, stk),
    do: scan_str_key(rest, orig, pos + 1, 0, acc, cnt, stk)

  defp parse_obj_next_key(<<"\n    ", rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_next_key_ws(rest, orig, pos + 5, acc, cnt, stk)

  defp parse_obj_next_key(<<"\n  ", rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_next_key_ws(rest, orig, pos + 3, acc, cnt, stk)

  defp parse_obj_next_key(<<?\s, ?\n, rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_next_key_ws(rest, orig, pos + 2, acc, cnt, stk)

  defp parse_obj_next_key(<<ws, rest::binary>>, orig, pos, acc, cnt, stk)
       when ws in [?\s, ?\n, ?\r, ?\t],
       do: parse_obj_next_key_ws(rest, orig, pos + 1, acc, cnt, stk)

  defp parse_obj_next_key(<<>>, _orig, _pos, _acc, _cnt, _stk),
    do: throw(:unexpected_end_of_buffer)

  defp parse_obj_next_key(other, _orig, _pos, _acc, _cnt, _stk),
    do: throw({:unexpected_token, other})

  defp parse_obj_next_key_ws(<<?", rest::binary>>, orig, pos, acc, cnt, stk),
    do: scan_str_key(rest, orig, pos + 1, 0, acc, cnt, stk)

  defp parse_obj_next_key_ws(<<" ", ?", rest::binary>>, orig, pos, acc, cnt, stk),
    do: scan_str_key(rest, orig, pos + 2, 0, acc, cnt, stk)

  defp parse_obj_next_key_ws(<<"        ", rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_next_key_ws(rest, orig, pos + 8, acc, cnt, stk)

  defp parse_obj_next_key_ws(<<"    ", rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_next_key_ws(rest, orig, pos + 4, acc, cnt, stk)

  defp parse_obj_next_key_ws(<<"  ", rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_next_key_ws(rest, orig, pos + 2, acc, cnt, stk)

  defp parse_obj_next_key_ws(<<ws, rest::binary>>, orig, pos, acc, cnt, stk)
       when ws in [?\s, ?\n, ?\r, ?\t],
       do: parse_obj_next_key_ws(rest, orig, pos + 1, acc, cnt, stk)

  defp parse_obj_next_key_ws(<<>>, _orig, _pos, _acc, _cnt, _stk),
    do: throw(:unexpected_end_of_buffer)

  defp parse_obj_next_key_ws(other, _orig, _pos, _acc, _cnt, _stk),
    do: throw({:unexpected_token, other})

  defp parse_colon(<<?:, ?\s, ?", rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: scan_str_obj(rest, orig, pos + 3, 0, key, acc, cnt, stk)

  defp parse_colon(<<?:, ?\s, rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: parse_obj_val(rest, orig, pos + 2, key, acc, cnt, stk)

  defp parse_colon(<<?:, rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: parse_obj_val(rest, orig, pos + 1, key, acc, cnt, stk)

  defp parse_colon(<<ws, rest::binary>>, orig, pos, key, acc, cnt, stk)
       when ws in [?\s, ?\n, ?\r, ?\t],
       do: parse_colon(rest, orig, pos + 1, key, acc, cnt, stk)

  defp parse_colon(<<>>, _orig, _pos, _key, _acc, _cnt, _stk),
    do: throw(:unexpected_end_of_buffer)

  defp parse_colon(other, _orig, _pos, _key, _acc, _cnt, _stk),
    do: throw({:unexpected_token, other})

  # Put 1-byte exponent clause ahead of 2-byte `?.` fraction clause so BEAM does not hoist
  # `bs_get_tail` onto every plain `0` value.
  defp parse_obj_val(<<d, rest::binary>>, orig, pos, key, acc, cnt, stk) when d in ?1..?9,
    do: parse_pos_int_obj(rest, d - ?0, orig, pos <<< 5 ||| 1, key, acc, cnt, stk)

  defp parse_obj_val(<<?0, e, rest::binary>>, orig, pos, key, acc, cnt, stk) when e in [?e, ?E] do
    {val, after_val, next_pos} = NumberParser.parse_int_exp(rest, orig, pos, 1, e)
    parse_obj_rest_bin(after_val, orig, next_pos, [{key, val} | acc], cnt + 1, stk)
  end

  defp parse_obj_val(<<?0, ?., d, rest::binary>>, orig, pos, key, acc, cnt, stk) when d in ?0..?9,
    do: parse_frac_obj(rest, d - ?0, orig, (pos + 3) <<< 5 ||| 1, key, acc, cnt, stk)

  defp parse_obj_val(<<?0, rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: finish_obj_val(rest, orig, pos + 1, [{key, 0} | acc], cnt + 1, stk)

  defp parse_obj_val(<<?{, rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: obj_start(rest, orig, pos + 1, [cnt, key, acc | stk])

  defp parse_obj_val(<<?[, rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: arr_start(rest, orig, pos + 1, [cnt, key, acc | stk])

  defp parse_obj_val(<<?n, ?u, ?l, ?l, rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: finish_obj_val(rest, orig, pos + 4, [{key, nil} | acc], cnt + 1, stk)

  defp parse_obj_val(<<?t, ?r, ?u, ?e, rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: finish_obj_val(rest, orig, pos + 4, [{key, true} | acc], cnt + 1, stk)

  defp parse_obj_val(<<?f, ?a, ?l, ?s, ?e, rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: finish_obj_val(rest, orig, pos + 5, [{key, false} | acc], cnt + 1, stk)

  defp parse_obj_val(<<?-, ?0, rest::binary>>, orig, pos, key, acc, cnt, stk) do
    {val, after_val, next_pos} = NumberParser.parse_neg_zero(rest, orig, pos)
    finish_obj_val_bin(after_val, orig, next_pos, [{key, val} | acc], cnt + 1, stk)
  end

  defp parse_obj_val(<<?-, d, rest::binary>>, orig, pos, key, acc, cnt, stk) when d in ?1..?9 do
    {val, after_val, next_pos} = NumberParser.parse_neg_int(rest, d - ?0, orig, pos, 2)
    finish_obj_val_bin(after_val, orig, next_pos, [{key, val} | acc], cnt + 1, stk)
  end

  defp parse_obj_val(<<?", rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: scan_str_obj(rest, orig, pos + 1, 0, key, acc, cnt, stk)

  defp parse_obj_val(<<ws, rest::binary>>, orig, pos, key, acc, cnt, stk)
       when ws in [?\s, ?\n, ?\r, ?\t],
       do: parse_obj_val(rest, orig, pos + 1, key, acc, cnt, stk)

  defp parse_obj_val(<<>>, _orig, _pos, _key, _acc, _cnt, _stk),
    do: throw(:unexpected_end_of_buffer)

  defp parse_obj_val(other, _orig, _pos, _key, _acc, _cnt, _stk),
    do: throw({:unexpected_token, other})

  defp parse_obj_rest(<<?,, rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_next_key(rest, orig, pos + 1, acc, cnt, stk)

  defp parse_obj_rest(<<?}, rest::binary>>, orig, pos, acc, cnt, stk),
    do: ret_val(rest, finish_map(acc, cnt), orig, pos + 1, stk)

  defp parse_obj_rest(<<"        ", rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_rest(rest, orig, pos + 8, acc, cnt, stk)

  defp parse_obj_rest(<<"    ", rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_rest(rest, orig, pos + 4, acc, cnt, stk)

  defp parse_obj_rest(<<"  ", rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_rest(rest, orig, pos + 2, acc, cnt, stk)

  defp parse_obj_rest(<<ws, rest::binary>>, orig, pos, acc, cnt, stk)
       when ws in [?\s, ?\n, ?\r, ?\t],
       do: parse_obj_rest(rest, orig, pos + 1, acc, cnt, stk)

  defp parse_obj_rest(<<>>, _orig, _pos, _acc, _cnt, _stk), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_rest(other, _orig, _pos, _acc, _cnt, _stk), do: throw({:unexpected_token, other})

  defp finish_map(acc, cnt) do
    map = :maps.from_list(acc)
    if map_size(map) == cnt, do: map, else: :maps.from_list(:lists.reverse(acc))
  end

  defp scan_str_key(<<w::56, rest::binary>> = bin, orig, start, len, acc, cnt, stk) do
    if (w &&& @high7) == 0 do
      ok_q = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = w + @add60_7 &&& bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (ok_q &&& ok_b) == @high7 ->
          scan_str_key(rest, orig, start, len + 7, acc, cnt, stk)

        ok_q < ok_b ->
          dispatch_hit(bin, ok_q, :finish_key_slice, orig, start, len, [acc, cnt, stk])

        true ->
          scan_str_key_tail(bin, orig, start, len, acc, cnt, stk)
      end
    else
      scan_str_key_tail(bin, orig, start, len, acc, cnt, stk)
    end
  end

  defp scan_str_key(bin, orig, start, len, acc, cnt, stk),
    do: scan_str_key_tail(bin, orig, start, len, acc, cnt, stk)

  defp finish_key_slice(after_q, orig, start, len, acc, cnt, stk),
    do: finish_key(after_q, orig, start + len + 1, binary_part(orig, start, len), acc, cnt, stk)

  defp scan_str_key_tail(<<c, rest::binary>>, orig, start, len, acc, cnt, stk)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_str_key_tail(rest, orig, start, len + 1, acc, cnt, stk)

  defp scan_str_key_tail(<<c, _::binary>> = bin, orig, start, len, acc, cnt, stk)
       when c >= 0x80 do
    {key, after_key, next_pos} = StringParser.scan_utf8(bin, orig, start, len)
    finish_key_bin(after_key, orig, next_pos, key, acc, cnt, stk)
  end

  defp scan_str_key_tail(<<?", rest::binary>>, orig, start, len, acc, cnt, stk),
    do: finish_key(rest, orig, start + len + 1, binary_part(orig, start, len), acc, cnt, stk)

  defp scan_str_key_tail(<<?\\, rest::binary>>, orig, start, len, acc, cnt, stk) do
    {key, after_key, next_pos} = StringParser.scan_escaped(rest, orig, start, len)
    finish_key_bin(after_key, orig, next_pos, key, acc, cnt, stk)
  end

  defp scan_str_key_tail(<<>>, _orig, _start, _len, _acc, _cnt, _stk),
    do: throw(:unexpected_end_of_buffer)

  defp scan_str_key_tail(other, _orig, _start, _len, _acc, _cnt, _stk),
    do: throw({:unexpected_token, other})

  defp finish_key(<<?:, ?", rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: scan_str_obj(rest, orig, pos + 2, 0, key, acc, cnt, stk)

  defp finish_key(<<?:, ?\s, ?", rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: scan_str_obj(rest, orig, pos + 3, 0, key, acc, cnt, stk)

  defp finish_key(<<?:, d, rest::binary>>, orig, pos, key, acc, cnt, stk) when d in ?1..?9,
    do: parse_pos_int_obj(rest, d - ?0, orig, (pos + 1) <<< 5 ||| 1, key, acc, cnt, stk)

  defp finish_key(<<?:, ?\s, d, rest::binary>>, orig, pos, key, acc, cnt, stk) when d in ?1..?9,
    do: parse_pos_int_obj(rest, d - ?0, orig, (pos + 2) <<< 5 ||| 1, key, acc, cnt, stk)

  defp finish_key(<<": null", rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: finish_obj_val(rest, orig, pos + 6, [{key, nil} | acc], cnt + 1, stk)

  defp finish_key(<<?:, ?\s, rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: parse_obj_val(rest, orig, pos + 2, key, acc, cnt, stk)

  defp finish_key(<<?:, rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: parse_obj_val(rest, orig, pos + 1, key, acc, cnt, stk)

  defp finish_key(rest, orig, pos, key, acc, cnt, stk),
    do: parse_colon(rest, orig, pos, key, acc, cnt, stk)

  defp scan_str_obj(<<w::56, rest::binary>> = bin, orig, start, len, key, acc, cnt, stk) do
    if (w &&& @high7) == 0 do
      ok_q = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = w + @add60_7 &&& bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (ok_q &&& ok_b) == @high7 ->
          scan_str_obj_14(rest, orig, start, len + 7, key, acc, cnt, stk)

        ok_q < ok_b ->
          dispatch_hit(bin, ok_q, :finish_obj_slice, orig, start, len, [key, acc, cnt, stk])

        true ->
          ok_c = w + @add60_7 &&& @high7
          ok_bs = bxor(w, @bslh7) + @low7 &&& @high7

          if ok_bs < ok_c and byte_size(orig) < @seg_limit do
            sl = start <<< 27 ||| len
            dispatch_hit(bin, ok_bs, :scan_obj_esc_bs, orig, :none, sl, [key, acc, cnt, stk])
          else
            scan_str_obj_tail(bin, orig, start, len, key, acc, cnt, stk)
          end
      end
    else
      scan_str_obj_tail(bin, orig, start, len, key, acc, cnt, stk)
    end
  end

  defp scan_str_obj(bin, orig, start, len, key, acc, cnt, stk),
    do: scan_str_obj_tail(bin, orig, start, len, key, acc, cnt, stk)

  # The same two-term mask as `swar_ascii_mask7/1` in `ExJSON.Parser.String`.
  defp scan_str_obj_14(<<w1::56, w2::56, rest::binary>> = bin, orig, s, len, key, acc, cnt, stk) do
    if (bxor(w1, @flip2_7) + @add5f_7 &&& bxor(w1, @bslh7) + @low7 &&&
          (bxor(w2, @flip2_7) + @add5f_7 &&& bxor(w2, @bslh7) + @low7) &&& @high7) == @high7 do
      scan_str_obj_14(rest, orig, s, len + 14, key, acc, cnt, stk)
    else
      scan_str_obj(bin, orig, s, len, key, acc, cnt, stk)
    end
  end

  defp scan_str_obj_14(bin, orig, s, len, key, acc, cnt, stk),
    do: scan_str_obj(bin, orig, s, len, key, acc, cnt, stk)

  defp finish_obj_slice(after_q, orig, start, len, key, acc, cnt, stk) do
    val = binary_part(orig, start, len)
    finish_obj_val(after_q, orig, start + len + 1, [{key, val} | acc], cnt + 1, stk)
  end

  defp scan_str_obj_tail(<<c, rest::binary>>, orig, start, len, key, acc, cnt, stk)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_str_obj_tail(rest, orig, start, len + 1, key, acc, cnt, stk)

  defp scan_str_obj_tail(<<c, _::binary>> = bin, orig, start, len, key, acc, cnt, stk)
       when c >= 0x80 do
    {val, after_val, next_pos} = StringParser.scan_utf8(bin, orig, start, len)
    finish_obj_val_bin(after_val, orig, next_pos, [{key, val} | acc], cnt + 1, stk)
  end

  defp scan_str_obj_tail(<<?", rest::binary>>, orig, start, len, key, acc, cnt, stk) do
    val = binary_part(orig, start, len)
    finish_obj_val(rest, orig, start + len + 1, [{key, val} | acc], cnt + 1, stk)
  end

  defp scan_str_obj_tail(<<?\\, rest::binary>>, orig, start, len, key, acc, cnt, stk)
       when byte_size(orig) < @seg_limit,
       do: scan_obj_esc_bs(rest, orig, :none, start <<< 27 ||| len, key, acc, cnt, stk)

  defp scan_str_obj_tail(<<?\\, rest::binary>>, orig, start, len, key, acc, cnt, stk) do
    {val, after_val, next_pos} = StringParser.scan_escaped(rest, orig, start, len)
    finish_obj_val_bin(after_val, orig, next_pos, [{key, val} | acc], cnt + 1, stk)
  end

  defp scan_str_obj_tail(<<>>, _orig, _start, _len, _key, _acc, _cnt, _stk),
    do: throw(:unexpected_end_of_buffer)

  defp scan_str_obj_tail(other, _orig, _start, _len, _key, _acc, _cnt, _stk),
    do: throw({:unexpected_token, other})

  # In-parser fast path for object string values with 1..4 simple escapes (coalescing \/\/)
  # under 128 MiB: packs {start, len} as `sl = start <<< 27 ||| len` (arity 8) so `sl <<< 4 ||| idx`
  # produces the 58-bit segment record directly; hands off to Parser.String on 5th segment/\u/UTF-8.
  defp scan_obj_esc_bs(<<?/, ?\\, ?/, rest::binary>>, orig, segs, sl, key, acc, cnt, stk),
    do: push_obj_seg(rest, orig, sl <<< 4 ||| 8, segs, key, acc, cnt, stk)

  defp scan_obj_esc_bs(<<?/, rest::binary>>, orig, segs, sl, key, acc, cnt, stk),
    do: push_obj_seg(rest, orig, sl <<< 4, segs, key, acc, cnt, stk)

  defp scan_obj_esc_bs(<<?n, rest::binary>>, orig, segs, sl, key, acc, cnt, stk),
    do: push_obj_seg(rest, orig, sl <<< 4 ||| 1, segs, key, acc, cnt, stk)

  defp scan_obj_esc_bs(<<?", rest::binary>>, orig, segs, sl, key, acc, cnt, stk),
    do: push_obj_seg(rest, orig, sl <<< 4 ||| 2, segs, key, acc, cnt, stk)

  defp scan_obj_esc_bs(<<?\\, rest::binary>>, orig, segs, sl, key, acc, cnt, stk),
    do: push_obj_seg(rest, orig, sl <<< 4 ||| 3, segs, key, acc, cnt, stk)

  defp scan_obj_esc_bs(<<?t, rest::binary>>, orig, segs, sl, key, acc, cnt, stk),
    do: push_obj_seg(rest, orig, sl <<< 4 ||| 4, segs, key, acc, cnt, stk)

  defp scan_obj_esc_bs(<<?r, rest::binary>>, orig, segs, sl, key, acc, cnt, stk),
    do: push_obj_seg(rest, orig, sl <<< 4 ||| 5, segs, key, acc, cnt, stk)

  defp scan_obj_esc_bs(<<?b, rest::binary>>, orig, segs, sl, key, acc, cnt, stk),
    do: push_obj_seg(rest, orig, sl <<< 4 ||| 6, segs, key, acc, cnt, stk)

  defp scan_obj_esc_bs(<<?f, rest::binary>>, orig, segs, sl, key, acc, cnt, stk),
    do: push_obj_seg(rest, orig, sl <<< 4 ||| 7, segs, key, acc, cnt, stk)

  defp scan_obj_esc_bs(rest, orig, segs, sl, key, acc, cnt, stk) do
    bin_acc = flush_obj_segs(segs, orig)
    start = sl >>> 27
    len = sl &&& @seg_mask27
    {val, after_val, next_pos} = StringParser.scan_escaped_acc(rest, orig, start, len, bin_acc)
    finish_obj_val_bin(after_val, orig, next_pos, [{key, val} | acc], cnt + 1, stk)
  end

  defp push_obj_seg(rest, orig, f, :none, key, acc, cnt, stk) do
    next = (f >>> 31) + (f >>> 4 &&& @seg_mask27) + 2 + ((f &&& 8) >>> 2)
    scan_obj_esc(rest, orig, f, next <<< 27, key, acc, cnt, stk)
  end

  defp push_obj_seg(rest, orig, f, [_, _, _ | f1] = segs, key, acc, cnt, stk)
       when is_integer(f1),
       do: handoff_obj_esc(rest, orig, f, segs, key, acc, cnt, stk)

  defp push_obj_seg(rest, orig, f, segs, key, acc, cnt, stk) do
    next = (f >>> 31) + (f >>> 4 &&& @seg_mask27) + 2 + ((f &&& 8) >>> 2)
    scan_obj_esc(rest, orig, [f | segs], next <<< 27, key, acc, cnt, stk)
  end

  defp handoff_obj_esc(rest, orig, f5, [f4, f3, f2 | f1], key, acc, cnt, stk) do
    next = (f5 >>> 31) + (f5 >>> 4 &&& @seg_mask27) + 2 + ((f5 &&& 8) >>> 2)

    bin_acc =
      <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary,
        seg_p(orig, f3)::binary, seg_e(f3)::binary, seg_p(orig, f4)::binary, seg_e(f4)::binary,
        seg_p(orig, f5)::binary, seg_e(f5)::binary>>

    {val, after_val, next_pos} = StringParser.scan_escaped_scan(rest, orig, next, bin_acc)
    finish_obj_val_bin(after_val, orig, next_pos, [{key, val} | acc], cnt + 1, stk)
  end

  defp scan_obj_esc(<<w::56, rest::binary>> = bin, orig, segs, sl, key, acc, cnt, stk) do
    if (w &&& @high7) == 0 do
      ok_c = w + @add60_7 &&& @high7
      ok_q = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (ok_c &&& ok_q &&& ok_b) == @high7 ->
          scan_obj_esc(rest, orig, segs, sl + 7, key, acc, cnt, stk)

        ok_b < ok_q and ok_b < ok_c ->
          dispatch_hit(bin, ok_b, :scan_obj_esc_bs, orig, segs, sl, [key, acc, cnt, stk])

        ok_q < ok_b and ok_q < ok_c ->
          dispatch_hit(bin, ok_q, :finish_obj_segs_next, orig, segs, sl, [key, acc, cnt, stk])

        true ->
          scan_obj_esc_tail(bin, orig, segs, sl, key, acc, cnt, stk)
      end
    else
      handoff_obj_utf8(bin, orig, segs, sl, key, acc, cnt, stk)
    end
  end

  defp scan_obj_esc(bin, orig, segs, sl, key, acc, cnt, stk),
    do: scan_obj_esc_tail(bin, orig, segs, sl, key, acc, cnt, stk)

  defp handoff_obj_utf8(bin, orig, segs, sl, key, acc, cnt, stk) do
    bin_acc = flush_obj_segs(segs, orig)
    start = sl >>> 27
    len = sl &&& @seg_mask27
    {val, after_val, next_pos} = StringParser.scan_escaped_utf8(bin, orig, start, len, bin_acc)
    finish_obj_val_bin(after_val, orig, next_pos, [{key, val} | acc], cnt + 1, stk)
  end

  defp finish_obj_segs_next(<<?,, ?", rest::binary>>, orig, segs, sl, key, acc, cnt, stk) do
    start = sl >>> 27
    len = sl &&& @seg_mask27
    val = build_obj_segs(segs, orig, start, len)
    scan_str_key(rest, orig, start + len + 3, 0, [{key, val} | acc], cnt + 1, stk)
  end

  defp finish_obj_segs_next(<<?}, rest::binary>>, orig, segs, sl, key, acc, cnt, stk) do
    start = sl >>> 27
    len = sl &&& @seg_mask27
    val = build_obj_segs(segs, orig, start, len)
    ret_val(rest, finish_map([{key, val} | acc], cnt + 1), orig, start + len + 2, stk)
  end

  defp finish_obj_segs_next(rest, orig, segs, sl, key, acc, cnt, stk) do
    start = sl >>> 27
    len = sl &&& @seg_mask27
    val = build_obj_segs(segs, orig, start, len)
    finish_obj_val(rest, orig, start + len + 1, [{key, val} | acc], cnt + 1, stk)
  end

  defp scan_obj_esc_tail(<<c, rest::binary>>, orig, segs, sl, key, acc, cnt, stk)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_obj_esc_tail(rest, orig, segs, sl + 1, key, acc, cnt, stk)

  defp scan_obj_esc_tail(<<?", rest::binary>>, orig, segs, sl, key, acc, cnt, stk),
    do: finish_obj_segs_next(rest, orig, segs, sl, key, acc, cnt, stk)

  defp scan_obj_esc_tail(<<?\\, rest::binary>>, orig, segs, sl, key, acc, cnt, stk),
    do: scan_obj_esc_bs(rest, orig, segs, sl, key, acc, cnt, stk)

  defp scan_obj_esc_tail(<<c, _::binary>> = bin, orig, segs, sl, key, acc, cnt, stk)
       when c >= 0x80,
       do: handoff_obj_utf8(bin, orig, segs, sl, key, acc, cnt, stk)

  defp scan_obj_esc_tail(<<>>, _orig, _segs, _sl, _key, _acc, _cnt, _stk),
    do: throw(:unexpected_end_of_buffer)

  defp scan_obj_esc_tail(other, _orig, _segs, _sl, _key, _acc, _cnt, _stk),
    do: throw({:unexpected_token, other})

  defp seg_p(orig, f), do: binary_part(orig, f >>> 31, f >>> 4 &&& @seg_mask27)
  defp seg_e(f), do: elem(@seg_esc_lit, f &&& 0xF)

  defp flush_obj_segs(:none, _orig), do: <<>>

  defp flush_obj_segs(f1, orig) when is_integer(f1),
    do: <<seg_p(orig, f1)::binary, seg_e(f1)::binary>>

  defp flush_obj_segs([f2 | f1], orig) when is_integer(f1),
    do: <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary>>

  defp flush_obj_segs([f3, f2 | f1], orig) when is_integer(f1) do
    <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary,
      seg_p(orig, f3)::binary, seg_e(f3)::binary>>
  end

  defp flush_obj_segs([f4, f3, f2 | f1], orig) do
    <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary,
      seg_p(orig, f3)::binary, seg_e(f3)::binary, seg_p(orig, f4)::binary, seg_e(f4)::binary>>
  end

  defp build_obj_segs(f1, orig, s, l) when is_integer(f1),
    do: <<seg_p(orig, f1)::binary, seg_e(f1)::binary, binary_part(orig, s, l)::binary>>

  defp build_obj_segs([f2 | f1], orig, s, l) when is_integer(f1) do
    <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary,
      binary_part(orig, s, l)::binary>>
  end

  defp build_obj_segs([f3, f2 | f1], orig, s, l) when is_integer(f1) do
    <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary,
      seg_p(orig, f3)::binary, seg_e(f3)::binary, binary_part(orig, s, l)::binary>>
  end

  defp build_obj_segs([f4, f3, f2 | f1], orig, s, l) do
    <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary,
      seg_p(orig, f3)::binary, seg_e(f3)::binary, seg_p(orig, f4)::binary, seg_e(f4)::binary,
      binary_part(orig, s, l)::binary>>
  end

  # Boundary wrappers start a fresh match context once after external StringParser/NumberParser
  # tuple returns so hot continuations keep bs_start_match4=[:resume].
  defp finish_key_bin(<<rest::binary>>, orig, pos, key, acc, cnt, stk),
    do: finish_key(rest, orig, pos, key, acc, cnt, stk)

  defp finish_obj_val_bin(<<rest::binary>>, orig, pos, acc, cnt, stk),
    do: finish_obj_val(rest, orig, pos, acc, cnt, stk)

  defp parse_obj_rest_bin(<<rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_rest(rest, orig, pos, acc, cnt, stk)

  defp finish_obj_val(<<?,, ?", rest::binary>>, orig, pos, acc, cnt, stk),
    do: scan_str_key(rest, orig, pos + 2, 0, acc, cnt, stk)

  defp finish_obj_val(<<",\n        ", rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_next_key_ws(rest, orig, pos + 10, acc, cnt, stk)

  defp finish_obj_val(<<",\n    ", rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_next_key_ws(rest, orig, pos + 6, acc, cnt, stk)

  defp finish_obj_val(<<",\n  ", rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_next_key_ws(rest, orig, pos + 4, acc, cnt, stk)

  defp finish_obj_val(<<?,, ?\s, ?\n, rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_next_key_ws(rest, orig, pos + 3, acc, cnt, stk)

  defp finish_obj_val(<<?}, rest::binary>>, orig, pos, acc, cnt, stk),
    do: ret_val(rest, finish_map(acc, cnt), orig, pos + 1, stk)

  defp finish_obj_val(<<"\n  ", rest::binary>>, orig, pos, acc, cnt, stk),
    do: parse_obj_rest(rest, orig, pos + 3, acc, cnt, stk)

  defp finish_obj_val(rest, orig, pos, acc, cnt, stk),
    do: parse_obj_rest(rest, orig, pos, acc, cnt, stk)

  # Hot positive integer and Clinger exact binary64 decimal fast paths inside objects.
  # Packing `sl = start <<< 5 ||| len` and `pf = pos <<< 5 ||| frac` keeps arity at 8; putting
  # `e/E` ahead of `?.` prevents BEAM from hoisting `bs_get_tail` onto every integer.
  defp parse_pos_int_obj(<<d, rest::binary>>, acc, orig, sl, key, obj_acc, cnt, stk)
       when d in ?0..?9 and (sl &&& 31) < 18,
       do: parse_pos_int_obj(rest, acc * 10 + (d - ?0), orig, sl + 1, key, obj_acc, cnt, stk)

  defp parse_pos_int_obj(<<d, rest::binary>>, _acc, orig, sl, key, obj_acc, cnt, stk)
       when d in ?0..?9 do
    {val, after_val, next_pos} = NumberParser.parse_big_int(rest, orig, sl >>> 5, (sl &&& 31) + 1)
    finish_obj_val_bin(after_val, orig, next_pos, [{key, val} | obj_acc], cnt + 1, stk)
  end

  defp parse_pos_int_obj(<<e, rest::binary>>, _acc, orig, sl, key, obj_acc, cnt, stk)
       when e in [?e, ?E] do
    {val, after_val, next_pos} = NumberParser.parse_int_exp(rest, orig, sl >>> 5, sl &&& 31, e)
    parse_obj_rest_bin(after_val, orig, next_pos, [{key, val} | obj_acc], cnt + 1, stk)
  end

  defp parse_pos_int_obj(<<?., d, rest::binary>>, acc, orig, sl, key, obj_acc, cnt, stk)
       when d in ?0..?9 and acc <= 900_719_925_474_099 do
    pf = ((sl >>> 5) + (sl &&& 31) + 2) <<< 5 ||| 1
    parse_frac_obj(rest, acc * 10 + (d - ?0), orig, pf, key, obj_acc, cnt, stk)
  end

  defp parse_pos_int_obj(<<?., d, rest::binary>>, _acc, orig, sl, key, obj_acc, cnt, stk)
       when d in ?0..?9 do
    {val, after_val, next_pos} = NumberParser.parse_frac(rest, orig, sl >>> 5, (sl &&& 31) + 2)
    finish_obj_val_bin(after_val, orig, next_pos, [{key, val} | obj_acc], cnt + 1, stk)
  end

  defp parse_pos_int_obj(rest, acc, orig, sl, key, obj_acc, cnt, stk),
    do: finish_obj_val(rest, orig, (sl >>> 5) + (sl &&& 31), [{key, acc} | obj_acc], cnt + 1, stk)

  defp parse_frac_obj(<<d, rest::binary>>, acc, orig, pf, key, obj_acc, cnt, stk)
       when d in ?0..?9 and acc <= 900_719_925_474_099 and (pf &&& 31) < 22,
       do: parse_frac_obj(rest, acc * 10 + (d - ?0), orig, pf + 33, key, obj_acc, cnt, stk)

  defp parse_frac_obj(<<d, rest::binary>>, _acc, orig, pf, key, obj_acc, cnt, stk)
       when d in ?0..?9 do
    {val, after_val, next_pos} = NumberParser.parse_frac_from(rest, orig, pf >>> 5)
    finish_obj_val_bin(after_val, orig, next_pos, [{key, val} | obj_acc], cnt + 1, stk)
  end

  defp parse_frac_obj(<<e, rest::binary>>, _acc, orig, pf, key, obj_acc, cnt, stk)
       when e in [?e, ?E] do
    {val, after_val, next_pos} = NumberParser.parse_exp_from(rest, orig, pf >>> 5)
    parse_obj_rest_bin(after_val, orig, next_pos, [{key, val} | obj_acc], cnt + 1, stk)
  end

  defp parse_frac_obj(rest, acc, orig, pf, key, obj_acc, cnt, stk) do
    pos = pf >>> 5

    val =
      if acc <= 9_007_199_254_740_992 do
        acc / elem(@pow10, pf &&& 31)
      else
        NumberParser.parse_float_from!(orig, pos)
      end

    finish_obj_val(rest, orig, pos, [{key, val} | obj_acc], cnt + 1, stk)
  end

  # Arrays (small 1..4-element lists reverse inline; nested containers push [acc | stk])
  defp arr_start(<<?", rest::binary>>, orig, pos, stk),
    do: scan_str_arr(rest, orig, pos + 1, 0, [], stk)

  defp arr_start(<<?{, rest::binary>>, orig, pos, stk),
    do: obj_start(rest, orig, pos + 1, [[] | stk])

  defp arr_start(<<?], rest::binary>>, orig, pos, stk),
    do: ret_val(rest, [], orig, pos + 1, stk)

  defp arr_start(<<"\n    ", rest::binary>>, orig, pos, stk),
    do: parse_arr_start_ws(rest, orig, pos + 5, stk)

  defp arr_start(<<"\n  ", rest::binary>>, orig, pos, stk),
    do: parse_arr_start_ws(rest, orig, pos + 3, stk)

  defp arr_start(<<ws, rest::binary>>, orig, pos, stk) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_start_ws(rest, orig, pos + 1, stk)

  defp arr_start(<<>>, _orig, _pos, _stk), do: throw(:unexpected_end_of_buffer)
  defp arr_start(bin, orig, pos, stk), do: parse_arr_val(bin, orig, pos, [], stk)

  defp parse_arr_start_ws(<<"    ", rest::binary>>, orig, pos, stk),
    do: parse_arr_start_ws(rest, orig, pos + 4, stk)

  defp parse_arr_start_ws(<<"  ", rest::binary>>, orig, pos, stk),
    do: parse_arr_start_ws(rest, orig, pos + 2, stk)

  defp parse_arr_start_ws(<<ws, rest::binary>>, orig, pos, stk) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_start_ws(rest, orig, pos + 1, stk)

  defp parse_arr_start_ws(<<?], rest::binary>>, orig, pos, stk),
    do: ret_val(rest, [], orig, pos + 1, stk)

  defp parse_arr_start_ws(<<>>, _orig, _pos, _stk), do: throw(:unexpected_end_of_buffer)
  defp parse_arr_start_ws(bin, orig, pos, stk), do: parse_arr_val(bin, orig, pos, [], stk)

  defp parse_arr_val(<<?", rest::binary>>, orig, pos, acc, stk),
    do: scan_str_arr(rest, orig, pos + 1, 0, acc, stk)

  defp parse_arr_val(<<?{, rest::binary>>, orig, pos, acc, stk),
    do: obj_start(rest, orig, pos + 1, [acc | stk])

  defp parse_arr_val(<<?[, rest::binary>>, orig, pos, acc, stk),
    do: arr_start(rest, orig, pos + 1, [acc | stk])

  defp parse_arr_val(<<d, rest::binary>>, orig, pos, acc, stk) when d in ?1..?9,
    do: parse_pos_int_arr(rest, d - ?0, orig, pos, 1, acc, stk)

  defp parse_arr_val(<<?0, e, rest::binary>>, orig, pos, acc, stk) when e in [?e, ?E] do
    {val, after_val, next_pos} = NumberParser.parse_int_exp(rest, orig, pos, 1, e)
    parse_arr_rest_bin(after_val, orig, next_pos, [val | acc], stk)
  end

  defp parse_arr_val(<<?0, ?., d, rest::binary>>, orig, pos, acc, stk) when d in ?0..?9,
    do: parse_frac_arr(rest, d - ?0, 1, orig, pos, 3, acc, stk)

  defp parse_arr_val(<<?0, rest::binary>>, orig, pos, acc, stk),
    do: finish_arr_val(rest, orig, pos + 1, [0 | acc], stk)

  defp parse_arr_val(<<?-, ?0, rest::binary>>, orig, pos, acc, stk) do
    {val, after_val, next_pos} = NumberParser.parse_neg_zero(rest, orig, pos)
    finish_arr_val_bin(after_val, orig, next_pos, [val | acc], stk)
  end

  defp parse_arr_val(<<?-, d, rest::binary>>, orig, pos, acc, stk) when d in ?1..?9 do
    {val, after_val, next_pos} = NumberParser.parse_neg_int(rest, d - ?0, orig, pos, 2)
    finish_arr_val_bin(after_val, orig, next_pos, [val | acc], stk)
  end

  defp parse_arr_val(<<?t, ?r, ?u, ?e, rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_rest(rest, orig, pos + 4, [true | acc], stk)

  defp parse_arr_val(<<?f, ?a, ?l, ?s, ?e, rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_rest(rest, orig, pos + 5, [false | acc], stk)

  defp parse_arr_val(<<?n, ?u, ?l, ?l, rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_rest(rest, orig, pos + 4, [nil | acc], stk)

  defp parse_arr_val(<<"    ", rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_val_ws(rest, orig, pos + 4, acc, stk)

  defp parse_arr_val(<<ws, rest::binary>>, orig, pos, acc, stk) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_val_ws(rest, orig, pos + 1, acc, stk)

  defp parse_arr_val(<<>>, _orig, _pos, _acc, _stk), do: throw(:unexpected_end_of_buffer)
  defp parse_arr_val(other, _orig, _pos, _acc, _stk), do: throw({:unexpected_token, other})

  defp parse_arr_val_ws(<<"    ", rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_val_ws(rest, orig, pos + 4, acc, stk)

  defp parse_arr_val_ws(<<"  ", rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_val_ws(rest, orig, pos + 2, acc, stk)

  defp parse_arr_val_ws(<<ws, rest::binary>>, orig, pos, acc, stk)
       when ws in [?\s, ?\n, ?\r, ?\t],
       do: parse_arr_val_ws(rest, orig, pos + 1, acc, stk)

  defp parse_arr_val_ws(bin, orig, pos, acc, stk), do: parse_arr_val(bin, orig, pos, acc, stk)

  defp parse_arr_rest(<<",\n        ", rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_val_ws(rest, orig, pos + 10, acc, stk)

  defp parse_arr_rest(<<",\n    ", rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_val_ws(rest, orig, pos + 6, acc, stk)

  defp parse_arr_rest(<<",\n  ", rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_val_ws(rest, orig, pos + 4, acc, stk)

  defp parse_arr_rest(<<?,, rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_val(rest, orig, pos + 1, acc, stk)

  defp parse_arr_rest(<<?], rest::binary>>, orig, pos, acc, stk),
    do: ret_val(rest, finish_arr(acc), orig, pos + 1, stk)

  defp parse_arr_rest(<<"    ", rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_rest(rest, orig, pos + 4, acc, stk)

  defp parse_arr_rest(<<"  ", rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_rest(rest, orig, pos + 2, acc, stk)

  defp parse_arr_rest(<<ws, rest::binary>>, orig, pos, acc, stk) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_rest(rest, orig, pos + 1, acc, stk)

  defp parse_arr_rest(<<>>, _orig, _pos, _acc, _stk), do: throw(:unexpected_end_of_buffer)
  defp parse_arr_rest(other, _orig, _pos, _acc, _stk), do: throw({:unexpected_token, other})

  defp finish_arr([a]), do: [a]
  defp finish_arr([b, a]), do: [a, b]
  defp finish_arr([c, b, a]), do: [a, b, c]
  defp finish_arr([d, c, b, a]), do: [a, b, c, d]
  defp finish_arr(acc), do: :lists.reverse(acc)

  defp scan_str_arr(<<w::56, rest::binary>> = bin, orig, start, len, acc, stk) do
    if (w &&& @high7) == 0 do
      ok_q = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = w + @add60_7 &&& bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (ok_q &&& ok_b) == @high7 ->
          scan_str_arr(rest, orig, start, len + 7, acc, stk)

        ok_q < ok_b ->
          dispatch_hit(bin, ok_q, :finish_arr_slice, orig, start, len, [acc, stk])

        true ->
          scan_str_arr_tail(bin, orig, start, len, acc, stk)
      end
    else
      scan_str_arr_tail(bin, orig, start, len, acc, stk)
    end
  end

  defp scan_str_arr(bin, orig, start, len, acc, stk),
    do: scan_str_arr_tail(bin, orig, start, len, acc, stk)

  defp finish_arr_slice(after_q, orig, start, len, acc, stk),
    do: finish_arr_val(after_q, orig, start + len + 1, [binary_part(orig, start, len) | acc], stk)

  defp scan_str_arr_tail(<<c, rest::binary>>, orig, start, len, acc, stk)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_str_arr_tail(rest, orig, start, len + 1, acc, stk)

  defp scan_str_arr_tail(<<c, _::binary>> = bin, orig, start, len, acc, stk) when c >= 0x80 do
    {val, after_val, next_pos} = StringParser.scan_utf8(bin, orig, start, len)
    finish_arr_val_bin(after_val, orig, next_pos, [val | acc], stk)
  end

  defp scan_str_arr_tail(<<?", rest::binary>>, orig, start, len, acc, stk),
    do: finish_arr_val(rest, orig, start + len + 1, [binary_part(orig, start, len) | acc], stk)

  defp scan_str_arr_tail(<<?\\, rest::binary>>, orig, start, len, acc, stk) do
    {val, after_val, next_pos} = StringParser.scan_escaped(rest, orig, start, len)
    finish_arr_val_bin(after_val, orig, next_pos, [val | acc], stk)
  end

  defp scan_str_arr_tail(<<>>, _orig, _start, _len, _acc, _stk),
    do: throw(:unexpected_end_of_buffer)

  defp scan_str_arr_tail(other, _orig, _start, _len, _acc, _stk),
    do: throw({:unexpected_token, other})

  defp finish_arr_val_bin(<<rest::binary>>, orig, pos, acc, stk),
    do: finish_arr_val(rest, orig, pos, acc, stk)

  defp parse_arr_rest_bin(<<rest::binary>>, orig, pos, acc, stk),
    do: parse_arr_rest(rest, orig, pos, acc, stk)

  defp finish_arr_val(<<?,, ?{, rest::binary>>, orig, pos, acc, stk),
    do: obj_start(rest, orig, pos + 2, [acc | stk])

  defp finish_arr_val(<<?,, ?", rest::binary>>, orig, pos, acc, stk),
    do: scan_str_arr(rest, orig, pos + 2, 0, acc, stk)

  defp finish_arr_val(<<?], rest::binary>>, orig, pos, acc, stk),
    do: ret_val(rest, finish_arr(acc), orig, pos + 1, stk)

  defp finish_arr_val(rest, orig, pos, acc, stk),
    do: parse_arr_rest(rest, orig, pos, acc, stk)

  defp parse_pos_int_arr(<<d, rest::binary>>, acc, orig, start, len, arr_acc, stk)
       when d in ?0..?9 and len < 18,
       do: parse_pos_int_arr(rest, acc * 10 + (d - ?0), orig, start, len + 1, arr_acc, stk)

  defp parse_pos_int_arr(<<d, rest::binary>>, _acc, orig, start, len, arr_acc, stk)
       when d in ?0..?9 do
    {val, after_val, next_pos} = NumberParser.parse_big_int(rest, orig, start, len + 1)
    finish_arr_val_bin(after_val, orig, next_pos, [val | arr_acc], stk)
  end

  defp parse_pos_int_arr(<<e, rest::binary>>, _acc, orig, start, len, arr_acc, stk)
       when e in [?e, ?E] do
    {val, after_val, next_pos} = NumberParser.parse_int_exp(rest, orig, start, len, e)
    parse_arr_rest_bin(after_val, orig, next_pos, [val | arr_acc], stk)
  end

  defp parse_pos_int_arr(<<?., d, rest::binary>>, acc, orig, start, len, arr_acc, stk)
       when d in ?0..?9 and acc <= 900_719_925_474_099,
       do: parse_frac_arr(rest, acc * 10 + (d - ?0), 1, orig, start, len + 2, arr_acc, stk)

  defp parse_pos_int_arr(<<?., d, rest::binary>>, _acc, orig, start, len, arr_acc, stk)
       when d in ?0..?9 do
    {val, after_val, next_pos} = NumberParser.parse_frac(rest, orig, start, len + 2)
    finish_arr_val_bin(after_val, orig, next_pos, [val | arr_acc], stk)
  end

  defp parse_pos_int_arr(rest, acc, orig, start, len, arr_acc, stk),
    do: finish_arr_val(rest, orig, start + len, [acc | arr_acc], stk)

  defp parse_frac_arr(<<d, rest::binary>>, acc, frac, orig, start, len, arr_acc, stk)
       when d in ?0..?9 and acc <= 900_719_925_474_099 and frac < 22,
       do: parse_frac_arr(rest, acc * 10 + (d - ?0), frac + 1, orig, start, len + 1, arr_acc, stk)

  defp parse_frac_arr(<<d, rest::binary>>, _acc, _frac, orig, start, len, arr_acc, stk)
       when d in ?0..?9 do
    {val, after_val, next_pos} = NumberParser.parse_frac(rest, orig, start, len + 1)
    finish_arr_val_bin(after_val, orig, next_pos, [val | arr_acc], stk)
  end

  defp parse_frac_arr(<<e, rest::binary>>, _acc, _frac, orig, start, len, arr_acc, stk)
       when e in [?e, ?E] do
    {val, after_val, next_pos} = NumberParser.parse_exp_sign(rest, orig, start, len + 1)
    parse_arr_rest_bin(after_val, orig, next_pos, [val | arr_acc], stk)
  end

  defp parse_frac_arr(rest, acc, frac, orig, start, len, arr_acc, stk) do
    val =
      if acc <= 9_007_199_254_740_992 do
        acc / elem(@pow10, frac)
      else
        NumberParser.parse_float!(binary_part(orig, start, len), start)
      end

    finish_arr_val(rest, orig, start + len, [val | arr_acc], stk)
  end
end
