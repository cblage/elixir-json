defmodule ExJSON.Parser.Core do
  @moduledoc false
  @dialyzer :no_improper_lists

  import Bitwise
  import ExJSON.Parser.SWAR
  import ExJSON.Parser.Words

  # Borrow-free 56-bit (7-byte) SWAR constants fit inside a 60-bit BEAM fixnum.
  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @add60_7 0x60606060606060
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C
  @flip2_7 0x02020202020202
  @add5f_7 0x5F5F5F5F5F5F5F

  @compile {:inline,
            ret_val: 5,
            ret_arr: 6,
            ret_obj: 8,
            finish_map: 2,
            finish_arr: 1,
            finish_key_slice: 7,
            finish_obj_slice: 8,
            finish_arr_slice: 6}

  # Top-level entry wrappers start a match context once; nested containers push type-tagged
  # frames ([arr_acc | stack] for arrays, [count, key, obj_acc | stack] for objects) and
  # tail-call through inlined ret_val/5 so every internal function keeps bs_start_match4=[:resume].
  def parse_obj_start(<<rest::binary>>, orig, pos), do: obj_start(rest, orig, pos, [])
  def parse_arr_start(<<rest::binary>>, orig, pos), do: arr_start(rest, orig, pos, [])

  # A string outside of a container. `bin` starts with a backslash or a non-ASCII byte, and `len`
  # plain bytes come before it.
  def parse_str(<<?\\, _::binary>> = bin, orig, start, len), do: str_slow(bin, [orig, start], len)
  def parse_str(<<bin::binary>>, orig, start, len), do: str_utf8(bin, [orig, start], len)

  defp ret_val(rest, val, _orig, pos, []), do: {val, rest, pos}

  defp ret_val(rest, val, orig, pos, [arr_acc | stack]) when is_list(arr_acc),
    do: finish_arr_val(rest, orig, pos, [val | arr_acc], stack)

  defp ret_val(rest, val, orig, pos, [count, key, obj_acc | stack]),
    do: finish_obj_val(rest, orig, pos, [{key, val} | obj_acc], count + 1, stack)

  def_number_path(:arr, [arr_acc, stk])
  def_number_path(:obj, [key, obj_acc, cnt, stk])

  defp ret_arr(rest, val, orig, pos, arr_acc, stk),
    do: finish_arr_val(rest, orig, pos, [val | arr_acc], stk)

  defp ret_obj(rest, val, orig, pos, key, obj_acc, cnt, stk),
    do: finish_obj_val(rest, orig, pos, [{key, val} | obj_acc], cnt + 1, stk)

  def_string_path()

  defp str_ret(<<rest::binary>>, val, pos, fr) do
    case fr do
      [orig, _start, acc | stk] when is_list(acc) ->
        finish_arr_val(rest, orig, pos, [val | acc], stk)

      [orig, _start, key, acc, cnt | stk] when is_binary(key) ->
        finish_obj_val(rest, orig, pos, [{key, val} | acc], cnt + 1, stk)

      [orig, _start, _, acc, cnt | stk] ->
        finish_key(rest, orig, pos, val, acc, cnt, stk)

      [_orig, _start] ->
        {val, rest, pos}
    end
  end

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

  defp parse_obj_val(<<d, rest::binary>>, orig, pos, key, acc, cnt, stk) when d in ?1..?9,
    do: parse_pos_int_obj(rest, d - ?0, orig, pos <<< 5 ||| 1, key, acc, cnt, stk)

  defp parse_obj_val(<<?0, e, rest::binary>>, orig, pos, key, acc, cnt, stk) when e in [?e, ?E],
    do: num_exp_obj(rest, 0, orig, pos, (pos + 2) <<< 7, key, acc, cnt, stk)

  defp parse_obj_val(<<?0, ?., d, rest::binary>>, orig, pos, key, acc, cnt, stk) when d in ?0..?9,
    do: num_frac7_obj(rest, d - ?0, orig, (pos + 3) <<< 12 ||| 193, key, acc, cnt, stk)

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

  defp parse_obj_val(<<?-, d, rest::binary>>, orig, pos, key, acc, cnt, stk) when d in ?0..?9,
    do: num_neg_obj(rest, d - ?0, orig, (pos + 2) <<< 12 ||| 160, key, acc, cnt, stk)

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
          str_slow(bin, [orig, start, :key, acc, cnt | stk], len)
      end
    else
      str_utf8(bin, [orig, start, :key, acc, cnt | stk], len)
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
       when c >= 0x80 or c == ?\\,
       do: str_slow(bin, [orig, start, :key, acc, cnt | stk], len)

  defp scan_str_key_tail(<<?", rest::binary>>, orig, start, len, acc, cnt, stk),
    do: finish_key(rest, orig, start + len + 1, binary_part(orig, start, len), acc, cnt, stk)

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
          str_slow(bin, [orig, start, key, acc, cnt | stk], len)
      end
    else
      str_utf8(bin, [orig, start, key, acc, cnt | stk], len)
    end
  end

  defp scan_str_obj(bin, orig, start, len, key, acc, cnt, stk),
    do: scan_str_obj_tail(bin, orig, start, len, key, acc, cnt, stk)

  # One test for two words. `clean_bits/2` in `ExJSON.Words` makes the same test for one word.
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
       when c >= 0x80 or c == ?\\,
       do: str_slow(bin, [orig, start, key, acc, cnt | stk], len)

  defp scan_str_obj_tail(<<?", rest::binary>>, orig, start, len, key, acc, cnt, stk) do
    val = binary_part(orig, start, len)
    finish_obj_val(rest, orig, start + len + 1, [{key, val} | acc], cnt + 1, stk)
  end

  defp scan_str_obj_tail(<<>>, _orig, _start, _len, _key, _acc, _cnt, _stk),
    do: throw(:unexpected_end_of_buffer)

  defp scan_str_obj_tail(other, _orig, _start, _len, _key, _acc, _cnt, _stk),
    do: throw({:unexpected_token, other})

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

  # `sl` packs the start and the length of the integer (`start <<< 5 ||| len`) to keep arity at 8.
  # The num_* functions for all other numbers come from def_number_path/2.
  defp parse_pos_int_obj(<<d, rest::binary>>, acc, orig, sl, key, obj_acc, cnt, stk)
       when d in ?0..?9 and (sl &&& 31) < 18,
       do: parse_pos_int_obj(rest, acc * 10 + (d - ?0), orig, sl + 1, key, obj_acc, cnt, stk)

  defp parse_pos_int_obj(<<d, rest::binary>>, acc, orig, sl, key, obj_acc, cnt, stk)
       when d in ?0..?9 do
    len = (sl &&& 31) + 1
    n = ((sl >>> 5) + len) <<< 12 ||| (len <<< 6 ||| 1)
    num_big_obj(rest, acc, d - ?0, orig, n, key, obj_acc, cnt, stk)
  end

  defp parse_pos_int_obj(<<e, rest::binary>>, acc, orig, sl, key, obj_acc, cnt, stk)
       when e in [?e, ?E] do
    n = ((sl >>> 5) + (sl &&& 31) + 1) <<< 7
    num_exp_obj(rest, acc, orig, sl >>> 5, n, key, obj_acc, cnt, stk)
  end

  defp parse_pos_int_obj(<<?., d, rest::binary>>, acc, orig, sl, key, obj_acc, cnt, stk)
       when d in ?0..?9 do
    len = (sl &&& 31) + 2
    n = ((sl >>> 5) + len) <<< 12 ||| (len <<< 6 ||| 1)
    num_frac7_obj(rest, acc * 10 + (d - ?0), orig, n, key, obj_acc, cnt, stk)
  end

  defp parse_pos_int_obj(rest, acc, orig, sl, key, obj_acc, cnt, stk),
    do: finish_obj_val(rest, orig, (sl >>> 5) + (sl &&& 31), [{key, acc} | obj_acc], cnt + 1, stk)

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

  defp parse_arr_val(<<?0, e, rest::binary>>, orig, pos, acc, stk) when e in [?e, ?E],
    do: num_exp_arr(rest, 0, orig, pos, (pos + 2) <<< 7, acc, stk)

  defp parse_arr_val(<<?0, ?., d, rest::binary>>, orig, pos, acc, stk) when d in ?0..?9,
    do: num_frac7_arr(rest, d - ?0, orig, (pos + 3) <<< 12 ||| 193, acc, stk)

  defp parse_arr_val(<<?0, rest::binary>>, orig, pos, acc, stk),
    do: finish_arr_val(rest, orig, pos + 1, [0 | acc], stk)

  defp parse_arr_val(<<?-, d, rest::binary>>, orig, pos, acc, stk) when d in ?0..?9,
    do: num_neg_arr(rest, d - ?0, orig, (pos + 2) <<< 12 ||| 160, acc, stk)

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
          str_slow(bin, [orig, start, acc | stk], len)
      end
    else
      str_utf8(bin, [orig, start, acc | stk], len)
    end
  end

  defp scan_str_arr(bin, orig, start, len, acc, stk),
    do: scan_str_arr_tail(bin, orig, start, len, acc, stk)

  defp finish_arr_slice(after_q, orig, start, len, acc, stk),
    do: finish_arr_val(after_q, orig, start + len + 1, [binary_part(orig, start, len) | acc], stk)

  defp scan_str_arr_tail(<<c, rest::binary>>, orig, start, len, acc, stk)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_str_arr_tail(rest, orig, start, len + 1, acc, stk)

  defp scan_str_arr_tail(<<c, _::binary>> = bin, orig, start, len, acc, stk)
       when c >= 0x80 or c == ?\\,
       do: str_slow(bin, [orig, start, acc | stk], len)

  defp scan_str_arr_tail(<<?", rest::binary>>, orig, start, len, acc, stk),
    do: finish_arr_val(rest, orig, start + len + 1, [binary_part(orig, start, len) | acc], stk)

  defp scan_str_arr_tail(<<>>, _orig, _start, _len, _acc, _stk),
    do: throw(:unexpected_end_of_buffer)

  defp scan_str_arr_tail(other, _orig, _start, _len, _acc, _stk),
    do: throw({:unexpected_token, other})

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

  defp parse_pos_int_arr(<<d, rest::binary>>, acc, orig, start, len, arr_acc, stk)
       when d in ?0..?9 do
    n = (start + len + 1) <<< 12 ||| ((len + 1) <<< 6 ||| 1)
    num_big_arr(rest, acc, d - ?0, orig, n, arr_acc, stk)
  end

  defp parse_pos_int_arr(<<e, rest::binary>>, acc, orig, start, len, arr_acc, stk)
       when e in [?e, ?E],
       do: num_exp_arr(rest, acc, orig, start, (start + len + 1) <<< 7, arr_acc, stk)

  defp parse_pos_int_arr(<<?., d, rest::binary>>, acc, orig, start, len, arr_acc, stk)
       when d in ?0..?9 do
    n = (start + len + 2) <<< 12 ||| ((len + 2) <<< 6 ||| 1)
    num_frac7_arr(rest, acc * 10 + (d - ?0), orig, n, arr_acc, stk)
  end

  defp parse_pos_int_arr(rest, acc, orig, start, len, arr_acc, stk),
    do: finish_arr_val(rest, orig, start + len, [acc | arr_acc], stk)
end
