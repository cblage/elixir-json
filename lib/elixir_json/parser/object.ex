defmodule ElixirJSON.Parser.Object do
  @moduledoc """
  Implements a JSON Object Parser for Bitstring values
  """

  import Bitwise

  alias ElixirJSON.Parser
  alias ElixirJSON.Parser.Array, as: ArrayParser
  alias ElixirJSON.Parser.Number, as: NumberParser
  alias ElixirJSON.Parser.String, as: StringParser

  # Borrow-free 56-bit (7-byte) SWAR constants fit inside a 60-bit BEAM fixnum.
  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @add60_7 0x60606060606060
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C
  @seg_limit 0x8000000
  @seg_mask27 0x7FFFFFF
  @seg_esc_lit {"/", "\n", "\"", "\\", "\t", "\r", "\b", "\f", "//"}

  # Exact IEEE 754 binary64 powers of 10 (10^0..10^22 are exact in binary64).
  @pow10 {1.0, 1.0e1, 1.0e2, 1.0e3, 1.0e4, 1.0e5, 1.0e6, 1.0e7, 1.0e8, 1.0e9, 1.0e10, 1.0e11,
          1.0e12, 1.0e13, 1.0e14, 1.0e15, 1.0e16, 1.0e17, 1.0e18, 1.0e19, 1.0e20, 1.0e21, 1.0e22}

  @doc """
  parses a valid JSON object value, returns its elixir representation

  ## Examples

      iex> ElixirJSON.Parser.Object.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ElixirJSON.Parser.Object.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ElixirJSON.Parser.Object.parse "[] "
      {:error, {:unexpected_token, "[] "}}

      iex> ElixirJSON.Parser.Object.parse "[]"
      {:error, {:unexpected_token, "[]"}}

      iex> ElixirJSON.Parser.Object.parse "[\\\"foo\\\", 1, 2, 1.5] lala"
      {:error, {:unexpected_token, "[\\\"foo\\\", 1, 2, 1.5] lala"}}

      iex> ElixirJSON.Parser.Object.parse "{\\\"result\\\": \\\"this will be a elixir result\\\"} lalal"
      {:ok, Enum.into([{"result", "this will be a elixir result"}], Map.new), " lalal"}
  """
  defdelegate parse(json), to: Parser, as: :parse_object

  # Objects (track count to skip :lists.reverse when all keys are distinct)
  @doc false
  def parse_obj_start(<<?", rest::binary>>, orig, pos),
    do: scan_str_key(rest, orig, pos + 1, 0, [], 0)

  def parse_obj_start(<<?}, rest::binary>>, _orig, pos), do: {%{}, rest, pos + 1}

  def parse_obj_start(<<"\n    ", rest::binary>>, orig, pos),
    do: parse_obj_start_ws(rest, orig, pos + 5)

  def parse_obj_start(<<"\n  ", rest::binary>>, orig, pos),
    do: parse_obj_start_ws(rest, orig, pos + 3)

  def parse_obj_start(<<ws, rest::binary>>, orig, pos) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_obj_start_ws(rest, orig, pos + 1)

  def parse_obj_start(<<>>, _orig, _pos), do: throw(:unexpected_end_of_buffer)
  def parse_obj_start(other, _orig, _pos), do: throw({:unexpected_token, other})

  defp parse_obj_start_ws(<<?", rest::binary>>, orig, pos),
    do: scan_str_key(rest, orig, pos + 1, 0, [], 0)

  defp parse_obj_start_ws(<<" ", ?", rest::binary>>, orig, pos),
    do: scan_str_key(rest, orig, pos + 2, 0, [], 0)

  defp parse_obj_start_ws(<<"        ", rest::binary>>, orig, pos),
    do: parse_obj_start_ws(rest, orig, pos + 8)

  defp parse_obj_start_ws(<<"    ", rest::binary>>, orig, pos),
    do: parse_obj_start_ws(rest, orig, pos + 4)

  defp parse_obj_start_ws(<<"  ", rest::binary>>, orig, pos),
    do: parse_obj_start_ws(rest, orig, pos + 2)

  defp parse_obj_start_ws(<<ws, rest::binary>>, orig, pos) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_obj_start_ws(rest, orig, pos + 1)

  defp parse_obj_start_ws(<<?}, rest::binary>>, _orig, pos), do: {%{}, rest, pos + 1}
  defp parse_obj_start_ws(<<>>, _orig, _pos), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_start_ws(other, _orig, _pos), do: throw({:unexpected_token, other})

  defp parse_obj_next_key(<<?", rest::binary>>, orig, pos, acc, count),
    do: scan_str_key(rest, orig, pos + 1, 0, acc, count)

  defp parse_obj_next_key(<<"\n    ", rest::binary>>, orig, pos, acc, count),
    do: parse_obj_next_key_ws(rest, orig, pos + 5, acc, count)

  defp parse_obj_next_key(<<"\n  ", rest::binary>>, orig, pos, acc, count),
    do: parse_obj_next_key_ws(rest, orig, pos + 3, acc, count)

  defp parse_obj_next_key(<<?\s, ?\n, rest::binary>>, orig, pos, acc, count),
    do: parse_obj_next_key_ws(rest, orig, pos + 2, acc, count)

  defp parse_obj_next_key(<<ws, rest::binary>>, orig, pos, acc, count)
       when ws in [?\s, ?\n, ?\r, ?\t],
       do: parse_obj_next_key_ws(rest, orig, pos + 1, acc, count)

  defp parse_obj_next_key(<<>>, _orig, _pos, _acc, _count), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_next_key(other, _orig, _pos, _acc, _count), do: throw({:unexpected_token, other})

  defp parse_obj_next_key_ws(<<?", rest::binary>>, orig, pos, acc, count),
    do: scan_str_key(rest, orig, pos + 1, 0, acc, count)

  defp parse_obj_next_key_ws(<<" ", ?", rest::binary>>, orig, pos, acc, count),
    do: scan_str_key(rest, orig, pos + 2, 0, acc, count)

  defp parse_obj_next_key_ws(<<"        ", rest::binary>>, orig, pos, acc, count),
    do: parse_obj_next_key_ws(rest, orig, pos + 8, acc, count)

  defp parse_obj_next_key_ws(<<"    ", rest::binary>>, orig, pos, acc, count),
    do: parse_obj_next_key_ws(rest, orig, pos + 4, acc, count)

  defp parse_obj_next_key_ws(<<"  ", rest::binary>>, orig, pos, acc, count),
    do: parse_obj_next_key_ws(rest, orig, pos + 2, acc, count)

  defp parse_obj_next_key_ws(<<ws, rest::binary>>, orig, pos, acc, count)
       when ws in [?\s, ?\n, ?\r, ?\t],
       do: parse_obj_next_key_ws(rest, orig, pos + 1, acc, count)

  defp parse_obj_next_key_ws(<<>>, _orig, _pos, _acc, _count),
    do: throw(:unexpected_end_of_buffer)

  defp parse_obj_next_key_ws(other, _orig, _pos, _acc, _count),
    do: throw({:unexpected_token, other})

  defp parse_colon(<<?:, ?\s, ?", rest::binary>>, orig, pos, key, acc, count),
    do: scan_str_obj(rest, orig, pos + 3, 0, key, acc, count)

  defp parse_colon(<<?:, ?\s, rest::binary>>, orig, pos, key, acc, count),
    do: parse_obj_val(rest, orig, pos + 2, key, acc, count)

  defp parse_colon(<<?:, rest::binary>>, orig, pos, key, acc, count),
    do: parse_obj_val(rest, orig, pos + 1, key, acc, count)

  defp parse_colon(<<ws, rest::binary>>, orig, pos, key, acc, count)
       when ws in [?\s, ?\n, ?\r, ?\t],
       do: parse_colon(rest, orig, pos + 1, key, acc, count)

  defp parse_colon(<<>>, _orig, _pos, _key, _acc, _count), do: throw(:unexpected_end_of_buffer)
  defp parse_colon(other, _orig, _pos, _key, _acc, _count), do: throw({:unexpected_token, other})

  defp parse_obj_val(<<d, rest::binary>>, orig, pos, key, acc, count) when d in ?1..?9,
    do: parse_pos_int_obj(rest, d - ?0, orig, pos, 1, key, acc, count)

  defp parse_obj_val(<<?0, ?., d, rest::binary>>, orig, pos, key, acc, count) when d in ?0..?9,
    do: parse_frac_obj(rest, d - ?0, 1, orig, pos + 3, key, acc, count)

  defp parse_obj_val(<<?0, e, rest::binary>>, orig, pos, key, acc, count) when e in [?e, ?E] do
    {val, after_val, next_pos} = NumberParser.parse_int_exp(rest, orig, pos, 1, e)
    parse_obj_rest(after_val, orig, next_pos, [{key, val} | acc], count + 1)
  end

  defp parse_obj_val(<<?0, rest::binary>>, orig, pos, key, acc, count),
    do: finish_obj_val(rest, orig, pos + 1, [{key, 0} | acc], count + 1)

  defp parse_obj_val(<<?{, rest::binary>>, orig, pos, key, acc, count) do
    {val, after_val, next_pos} = parse_obj_start(rest, orig, pos + 1)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | acc], count + 1)
  end

  defp parse_obj_val(<<?[, rest::binary>>, orig, pos, key, acc, count) do
    {val, after_val, next_pos} = ArrayParser.parse_arr_start(rest, orig, pos + 1)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | acc], count + 1)
  end

  defp parse_obj_val(<<?n, ?u, ?l, ?l, rest::binary>>, orig, pos, key, acc, count),
    do: finish_obj_val(rest, orig, pos + 4, [{key, nil} | acc], count + 1)

  defp parse_obj_val(<<?t, ?r, ?u, ?e, rest::binary>>, orig, pos, key, acc, count),
    do: finish_obj_val(rest, orig, pos + 4, [{key, true} | acc], count + 1)

  defp parse_obj_val(<<?f, ?a, ?l, ?s, ?e, rest::binary>>, orig, pos, key, acc, count),
    do: finish_obj_val(rest, orig, pos + 5, [{key, false} | acc], count + 1)

  defp parse_obj_val(<<?-, ?0, rest::binary>>, orig, pos, key, acc, count) do
    {val, after_val, next_pos} = NumberParser.parse_neg_zero(rest, orig, pos)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | acc], count + 1)
  end

  defp parse_obj_val(<<?-, d, rest::binary>>, orig, pos, key, acc, count) when d in ?1..?9 do
    {val, after_val, next_pos} = NumberParser.parse_neg_int(rest, d - ?0, orig, pos, 2)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | acc], count + 1)
  end

  defp parse_obj_val(<<?", rest::binary>>, orig, pos, key, acc, count),
    do: scan_str_obj(rest, orig, pos + 1, 0, key, acc, count)

  defp parse_obj_val(<<ws, rest::binary>>, orig, pos, key, acc, count)
       when ws in [?\s, ?\n, ?\r, ?\t],
       do: parse_obj_val(rest, orig, pos + 1, key, acc, count)

  defp parse_obj_val(<<>>, _orig, _pos, _key, _acc, _count), do: throw(:unexpected_end_of_buffer)

  defp parse_obj_val(other, _orig, _pos, _key, _acc, _count),
    do: throw({:unexpected_token, other})

  defp parse_obj_rest(<<?,, rest::binary>>, orig, pos, acc, count),
    do: parse_obj_next_key(rest, orig, pos + 1, acc, count)

  defp parse_obj_rest(<<?}, rest::binary>>, _orig, pos, acc, count),
    do: {finish_map(acc, count), rest, pos + 1}

  defp parse_obj_rest(<<"        ", rest::binary>>, orig, pos, acc, count),
    do: parse_obj_rest(rest, orig, pos + 8, acc, count)

  defp parse_obj_rest(<<"    ", rest::binary>>, orig, pos, acc, count),
    do: parse_obj_rest(rest, orig, pos + 4, acc, count)

  defp parse_obj_rest(<<"  ", rest::binary>>, orig, pos, acc, count),
    do: parse_obj_rest(rest, orig, pos + 2, acc, count)

  defp parse_obj_rest(<<ws, rest::binary>>, orig, pos, acc, count)
       when ws in [?\s, ?\n, ?\r, ?\t],
       do: parse_obj_rest(rest, orig, pos + 1, acc, count)

  defp parse_obj_rest(<<>>, _orig, _pos, _acc, _count), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_rest(other, _orig, _pos, _acc, _count), do: throw({:unexpected_token, other})

  @compile {:inline, finish_map: 2}
  defp finish_map(acc, count) do
    map = :maps.from_list(acc)
    if map_size(map) == count, do: map, else: :maps.from_list(:lists.reverse(acc))
  end

  # Borrow-free 56-bit (7-byte) SWAR string scanners with exact closing-quote position dispatch.
  @compile {:inline,
            finish_key_lo: 7,
            finish_key_hi: 8,
            finish_obj_lo: 8,
            finish_obj_hi: 8,
            scan_str_obj_hit: 8,
            push_obj_seg: 8,
            seg_p: 2,
            seg_e: 1,
            build_obj_segs: 4}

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

  defp scan_str_key(<<w::56, rest::binary>> = bin, orig, start, len, acc, count) do
    if (w &&& @high7) == 0 do
      ok_q = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = w + @add60_7 &&& bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (ok_q &&& ok_b) == @high7 ->
          scan_str_key(rest, orig, start, len + 7, acc, count)

        ok_q < ok_b and ok_q < 0x80808080000000 ->
          finish_key_lo(bin, ok_q, orig, start, len, acc, count)

        ok_q < ok_b ->
          finish_key_hi(bin, rest, ok_q, orig, start, len, acc, count)

        true ->
          scan_str_key_tail(bin, orig, start, len, acc, count)
      end
    else
      scan_str_key_tail(bin, orig, start, len, acc, count)
    end
  end

  defp scan_str_key(bin, orig, start, len, acc, count),
    do: scan_str_key_tail(bin, orig, start, len, acc, count)

  defp finish_key_lo(bin, ok_q, orig, start, len, acc, count) do
    cond do
      ok_q < 0x80000000000000 ->
        <<_::8, after_q::binary>> = bin
        finish_key(after_q, orig, start + len + 1, binary_part(orig, start, len), acc, count)

      ok_q < 0x80800000000000 ->
        <<_::16, after_q::binary>> = bin
        finish_key(after_q, orig, start + len + 2, binary_part(orig, start, len + 1), acc, count)

      ok_q < 0x80808000000000 ->
        <<_::24, after_q::binary>> = bin
        finish_key(after_q, orig, start + len + 3, binary_part(orig, start, len + 2), acc, count)

      true ->
        <<_::32, after_q::binary>> = bin
        finish_key(after_q, orig, start + len + 4, binary_part(orig, start, len + 3), acc, count)
    end
  end

  defp finish_key_hi(bin, rest, ok_q, orig, start, len, acc, count) do
    cond do
      ok_q < 0x80808080800000 ->
        <<_::40, after_q::binary>> = bin
        finish_key(after_q, orig, start + len + 5, binary_part(orig, start, len + 4), acc, count)

      ok_q < 0x80808080808000 ->
        <<_::48, after_q::binary>> = bin
        finish_key(after_q, orig, start + len + 6, binary_part(orig, start, len + 5), acc, count)

      true ->
        finish_key(rest, orig, start + len + 7, binary_part(orig, start, len + 6), acc, count)
    end
  end

  defp scan_str_key_tail(<<c, rest::binary>>, orig, start, len, acc, count)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_str_key_tail(rest, orig, start, len + 1, acc, count)

  defp scan_str_key_tail(<<c, _::binary>> = bin, orig, start, len, acc, count) when c >= 0x80 do
    {key, after_key, next_pos} = StringParser.scan_utf8(bin, orig, start, len)
    finish_key(after_key, orig, next_pos, key, acc, count)
  end

  defp scan_str_key_tail(<<?", rest::binary>>, orig, start, len, acc, count),
    do: finish_key(rest, orig, start + len + 1, binary_part(orig, start, len), acc, count)

  defp scan_str_key_tail(<<?\\, rest::binary>>, orig, start, len, acc, count) do
    {key, after_key, next_pos} = StringParser.scan_escaped(rest, orig, start, len)
    finish_key(after_key, orig, next_pos, key, acc, count)
  end

  defp scan_str_key_tail(<<>>, _orig, _start, _len, _acc, _count),
    do: throw(:unexpected_end_of_buffer)

  defp scan_str_key_tail(other, _orig, _start, _len, _acc, _count),
    do: throw({:unexpected_token, other})

  defp finish_key(<<?:, ?", rest::binary>>, orig, pos, key, acc, count),
    do: scan_str_obj(rest, orig, pos + 2, 0, key, acc, count)

  defp finish_key(<<?:, ?\s, ?", rest::binary>>, orig, pos, key, acc, count),
    do: scan_str_obj(rest, orig, pos + 3, 0, key, acc, count)

  defp finish_key(<<?:, d, rest::binary>>, orig, pos, key, acc, count) when d in ?1..?9,
    do: parse_pos_int_obj(rest, d - ?0, orig, pos + 1, 1, key, acc, count)

  defp finish_key(<<?:, ?\s, d, rest::binary>>, orig, pos, key, acc, count) when d in ?1..?9,
    do: parse_pos_int_obj(rest, d - ?0, orig, pos + 2, 1, key, acc, count)

  defp finish_key(<<": null", rest::binary>>, orig, pos, key, acc, count),
    do: finish_obj_val(rest, orig, pos + 6, [{key, nil} | acc], count + 1)

  defp finish_key(<<?:, ?\s, rest::binary>>, orig, pos, key, acc, count),
    do: parse_obj_val(rest, orig, pos + 2, key, acc, count)

  defp finish_key(<<?:, rest::binary>>, orig, pos, key, acc, count),
    do: parse_obj_val(rest, orig, pos + 1, key, acc, count)

  defp finish_key(rest, orig, pos, key, acc, count),
    do: parse_colon(rest, orig, pos, key, acc, count)

  defp scan_str_obj(<<w::56, rest::binary>> = bin, orig, start, len, key, acc, count) do
    if (w &&& @high7) == 0 do
      ok_q = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = w + @add60_7 &&& bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (ok_q &&& ok_b) == @high7 ->
          scan_str_obj_14(rest, orig, start, len + 7, key, acc, count)

        ok_q < ok_b and ok_q < 0x80808080000000 ->
          finish_obj_lo(bin, ok_q, orig, start, len, key, acc, count)

        ok_q < ok_b ->
          finish_obj_hi(bin, ok_q, orig, start, len, key, acc, count)

        true ->
          scan_str_obj_hit(bin, w, orig, start, len, key, acc, count)
      end
    else
      scan_str_obj_tail(bin, orig, start, len, key, acc, count)
    end
  end

  defp scan_str_obj(bin, orig, start, len, key, acc, count),
    do: scan_str_obj_tail(bin, orig, start, len, key, acc, count)

  defp scan_str_obj_14(<<w1::56, w2::56, rest::binary>> = bin, orig, start, len, key, acc, count) do
    if ((w1 ||| w2) &&& @high7) == 0 and
         (w1 + @add60_7 &&& bxor(w1, @quot7) + @low7 &&& bxor(w1, @bslh7) + @low7 &&&
            (w2 + @add60_7 &&& bxor(w2, @quot7) + @low7 &&& bxor(w2, @bslh7) + @low7) &&&
            @high7) == @high7 do
      scan_str_obj_14(rest, orig, start, len + 14, key, acc, count)
    else
      scan_str_obj(bin, orig, start, len, key, acc, count)
    end
  end

  defp scan_str_obj_14(bin, orig, start, len, key, acc, count),
    do: scan_str_obj(bin, orig, start, len, key, acc, count)

  defp finish_obj_lo(bin, ok_q, orig, start, len, key, acc, count) do
    cond do
      ok_q < 0x80000000000000 ->
        <<_::8, after_q::binary>> = bin
        val = binary_part(orig, start, len)
        finish_obj_val(after_q, orig, start + len + 1, [{key, val} | acc], count + 1)

      ok_q < 0x80800000000000 ->
        <<_::16, after_q::binary>> = bin
        val = binary_part(orig, start, len + 1)
        finish_obj_val(after_q, orig, start + len + 2, [{key, val} | acc], count + 1)

      ok_q < 0x80808000000000 ->
        <<_::24, after_q::binary>> = bin
        val = binary_part(orig, start, len + 2)
        finish_obj_val(after_q, orig, start + len + 3, [{key, val} | acc], count + 1)

      true ->
        <<_::32, after_q::binary>> = bin
        val = binary_part(orig, start, len + 3)
        finish_obj_val(after_q, orig, start + len + 4, [{key, val} | acc], count + 1)
    end
  end

  defp finish_obj_hi(bin, ok_q, orig, start, len, key, acc, count) do
    cond do
      ok_q < 0x80808080800000 ->
        <<_::40, after_q::binary>> = bin
        val = binary_part(orig, start, len + 4)
        finish_obj_val(after_q, orig, start + len + 5, [{key, val} | acc], count + 1)

      ok_q < 0x80808080808000 ->
        <<_::48, after_q::binary>> = bin
        val = binary_part(orig, start, len + 5)
        finish_obj_val(after_q, orig, start + len + 6, [{key, val} | acc], count + 1)

      true ->
        <<_::56, after_q::binary>> = bin
        val = binary_part(orig, start, len + 6)
        finish_obj_val(after_q, orig, start + len + 7, [{key, val} | acc], count + 1)
    end
  end

  defp scan_str_obj_tail(<<c, rest::binary>>, orig, start, len, key, acc, count)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_str_obj_tail(rest, orig, start, len + 1, key, acc, count)

  defp scan_str_obj_tail(<<c, _::binary>> = bin, orig, start, len, key, acc, count)
       when c >= 0x80 do
    {val, after_val, next_pos} = StringParser.scan_utf8(bin, orig, start, len)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | acc], count + 1)
  end

  defp scan_str_obj_tail(<<?", rest::binary>>, orig, start, len, key, acc, count) do
    val = binary_part(orig, start, len)
    finish_obj_val(rest, orig, start + len + 1, [{key, val} | acc], count + 1)
  end

  defp scan_str_obj_tail(<<?\\, rest::binary>>, orig, start, len, key, acc, count),
    do: scan_obj_esc_bs(rest, orig, start, len, [], key, acc, count)

  defp scan_str_obj_tail(<<>>, _orig, _start, _len, _key, _acc, _count),
    do: throw(:unexpected_end_of_buffer)

  defp scan_str_obj_tail(other, _orig, _start, _len, _key, _acc, _count),
    do: throw({:unexpected_token, other})

  # In-parser fast path for object string values with 1..4 simple escapes (coalescing \/\/)
  # under 128 MiB: keeps the match context live through finish_obj_segs_next and builds the
  # final binary in one bs_create_bin; hands off to Parser.String on a 5th segment, \u, or UTF-8.
  defp scan_str_obj_hit(bin, w, orig, start, len, key, acc, count) do
    ok_c = w + @add60_7 &&& @high7
    ok_bs = bxor(w, @bslh7) + @low7 &&& @high7

    if ok_bs < ok_c do
      dispatch_hit(bin, ok_bs, :scan_obj_esc_bs, orig, start, len, [[], key, acc, count])
    else
      scan_str_obj_tail(bin, orig, start, len, key, acc, count)
    end
  end

  defp scan_obj_esc_bs(<<?/, ?\\, ?/, rest::binary>>, orig, start, len, segs, key, acc, count)
       when byte_size(orig) < @seg_limit do
    f = start <<< 31 ||| len <<< 4 ||| 8
    push_obj_seg(rest, orig, start + len + 4, f, segs, key, acc, count)
  end

  defp scan_obj_esc_bs(<<?/, rest::binary>>, orig, start, len, segs, key, acc, count)
       when byte_size(orig) < @seg_limit do
    f = start <<< 31 ||| len <<< 4
    push_obj_seg(rest, orig, start + len + 2, f, segs, key, acc, count)
  end

  defp scan_obj_esc_bs(<<?n, rest::binary>>, orig, start, len, segs, key, acc, count)
       when byte_size(orig) < @seg_limit do
    f = start <<< 31 ||| len <<< 4 ||| 1
    push_obj_seg(rest, orig, start + len + 2, f, segs, key, acc, count)
  end

  defp scan_obj_esc_bs(<<?", rest::binary>>, orig, start, len, segs, key, acc, count)
       when byte_size(orig) < @seg_limit do
    f = start <<< 31 ||| len <<< 4 ||| 2
    push_obj_seg(rest, orig, start + len + 2, f, segs, key, acc, count)
  end

  defp scan_obj_esc_bs(<<?\\, rest::binary>>, orig, start, len, segs, key, acc, count)
       when byte_size(orig) < @seg_limit do
    f = start <<< 31 ||| len <<< 4 ||| 3
    push_obj_seg(rest, orig, start + len + 2, f, segs, key, acc, count)
  end

  defp scan_obj_esc_bs(<<?t, rest::binary>>, orig, start, len, segs, key, acc, count)
       when byte_size(orig) < @seg_limit do
    f = start <<< 31 ||| len <<< 4 ||| 4
    push_obj_seg(rest, orig, start + len + 2, f, segs, key, acc, count)
  end

  defp scan_obj_esc_bs(<<?r, rest::binary>>, orig, start, len, segs, key, acc, count)
       when byte_size(orig) < @seg_limit do
    f = start <<< 31 ||| len <<< 4 ||| 5
    push_obj_seg(rest, orig, start + len + 2, f, segs, key, acc, count)
  end

  defp scan_obj_esc_bs(<<?b, rest::binary>>, orig, start, len, segs, key, acc, count)
       when byte_size(orig) < @seg_limit do
    f = start <<< 31 ||| len <<< 4 ||| 6
    push_obj_seg(rest, orig, start + len + 2, f, segs, key, acc, count)
  end

  defp scan_obj_esc_bs(<<?f, rest::binary>>, orig, start, len, segs, key, acc, count)
       when byte_size(orig) < @seg_limit do
    f = start <<< 31 ||| len <<< 4 ||| 7
    push_obj_seg(rest, orig, start + len + 2, f, segs, key, acc, count)
  end

  defp scan_obj_esc_bs(rest, orig, start, len, segs, key, acc, count) do
    bin_acc = flush_obj_segs(segs, orig)
    {val, after_val, next_pos} = StringParser.scan_escaped_acc(rest, orig, start, len, bin_acc)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | acc], count + 1)
  end

  defp push_obj_seg(rest, orig, next_start, f, [_, _, _, _] = segs, key, acc, count) do
    handoff_obj_esc(rest, orig, next_start, f, segs, key, acc, count)
  end

  defp push_obj_seg(rest, orig, next_start, f, segs, key, acc, count) do
    scan_obj_esc(rest, orig, next_start, 0, [f | segs], key, acc, count)
  end

  defp handoff_obj_esc(rest, orig, next_start, f5, [f4, f3, f2, f1], key, acc, count) do
    bin_acc =
      <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary,
        seg_p(orig, f3)::binary, seg_e(f3)::binary, seg_p(orig, f4)::binary, seg_e(f4)::binary,
        seg_p(orig, f5)::binary, seg_e(f5)::binary>>

    {val, after_val, next_pos} = StringParser.scan_escaped_scan(rest, orig, next_start, bin_acc)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | acc], count + 1)
  end

  defp scan_obj_esc(<<w::56, rest::binary>> = bin, orig, start, len, segs, key, acc, count) do
    if (w &&& @high7) == 0 do
      ok_c = w + @add60_7 &&& @high7
      ok_q = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (ok_c &&& ok_q &&& ok_b) == @high7 ->
          scan_obj_esc(rest, orig, start, len + 7, segs, key, acc, count)

        ok_b < ok_q and ok_b < ok_c ->
          dispatch_hit(bin, ok_b, :scan_obj_esc_bs, orig, start, len, [segs, key, acc, count])

        ok_q < ok_b and ok_q < ok_c ->
          dispatch_hit(bin, ok_q, :finish_obj_segs_next, orig, start, len, [segs, key, acc, count])

        true ->
          scan_obj_esc_tail(bin, orig, start, len, segs, key, acc, count)
      end
    else
      handoff_obj_utf8(bin, orig, start, len, segs, key, acc, count)
    end
  end

  defp scan_obj_esc(bin, orig, start, len, segs, key, acc, count),
    do: scan_obj_esc_tail(bin, orig, start, len, segs, key, acc, count)

  defp handoff_obj_utf8(bin, orig, start, len, segs, key, acc, count) do
    bin_acc = flush_obj_segs(segs, orig)
    {val, after_val, next_pos} = StringParser.scan_escaped_utf8(bin, orig, start, len, bin_acc)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | acc], count + 1)
  end

  defp finish_obj_segs_next(<<?,, ?", rest::binary>>, orig, start, len, segs, key, acc, count) do
    val = build_obj_segs(segs, orig, start, len)
    scan_str_key(rest, orig, start + len + 3, 0, [{key, val} | acc], count + 1)
  end

  defp finish_obj_segs_next(<<?}, rest::binary>>, orig, start, len, segs, key, acc, count) do
    val = build_obj_segs(segs, orig, start, len)
    {finish_map([{key, val} | acc], count + 1), rest, start + len + 2}
  end

  defp finish_obj_segs_next(rest, orig, start, len, segs, key, acc, count) do
    val = build_obj_segs(segs, orig, start, len)
    finish_obj_val(rest, orig, start + len + 1, [{key, val} | acc], count + 1)
  end

  defp scan_obj_esc_tail(<<c, rest::binary>>, orig, start, len, segs, key, acc, count)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_obj_esc_tail(rest, orig, start, len + 1, segs, key, acc, count)

  defp scan_obj_esc_tail(<<?", rest::binary>>, orig, start, len, segs, key, acc, count),
    do: finish_obj_segs_next(rest, orig, start, len, segs, key, acc, count)

  defp scan_obj_esc_tail(<<?\\, rest::binary>>, orig, start, len, segs, key, acc, count),
    do: scan_obj_esc_bs(rest, orig, start, len, segs, key, acc, count)

  defp scan_obj_esc_tail(<<c, _::binary>> = bin, orig, start, len, segs, key, acc, count)
       when c >= 0x80,
       do: handoff_obj_utf8(bin, orig, start, len, segs, key, acc, count)

  defp scan_obj_esc_tail(<<>>, _orig, _start, _len, _segs, _key, _acc, _count),
    do: throw(:unexpected_end_of_buffer)

  defp scan_obj_esc_tail(other, _orig, _start, _len, _segs, _key, _acc, _count),
    do: throw({:unexpected_token, other})

  defp seg_p(orig, f), do: binary_part(orig, f >>> 31, f >>> 4 &&& @seg_mask27)
  defp seg_e(f), do: elem(@seg_esc_lit, f &&& 0xF)

  defp flush_obj_segs([], _orig), do: <<>>
  defp flush_obj_segs([f1], orig), do: <<seg_p(orig, f1)::binary, seg_e(f1)::binary>>

  defp flush_obj_segs([f2, f1], orig),
    do: <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary>>

  defp flush_obj_segs([f3, f2, f1], orig) do
    <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary,
      seg_p(orig, f3)::binary, seg_e(f3)::binary>>
  end

  defp flush_obj_segs([f4, f3, f2, f1], orig) do
    <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary,
      seg_p(orig, f3)::binary, seg_e(f3)::binary, seg_p(orig, f4)::binary, seg_e(f4)::binary>>
  end

  defp build_obj_segs([f1], orig, s, l),
    do: <<seg_p(orig, f1)::binary, seg_e(f1)::binary, binary_part(orig, s, l)::binary>>

  defp build_obj_segs([f2, f1], orig, s, l) do
    <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary,
      binary_part(orig, s, l)::binary>>
  end

  defp build_obj_segs([f3, f2, f1], orig, s, l) do
    <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary,
      seg_p(orig, f3)::binary, seg_e(f3)::binary, binary_part(orig, s, l)::binary>>
  end

  defp build_obj_segs([f4, f3, f2, f1], orig, s, l) do
    <<seg_p(orig, f1)::binary, seg_e(f1)::binary, seg_p(orig, f2)::binary, seg_e(f2)::binary,
      seg_p(orig, f3)::binary, seg_e(f3)::binary, seg_p(orig, f4)::binary, seg_e(f4)::binary,
      binary_part(orig, s, l)::binary>>
  end

  defp finish_obj_val(<<?,, ?", rest::binary>>, orig, pos, acc, count),
    do: scan_str_key(rest, orig, pos + 2, 0, acc, count)

  defp finish_obj_val(<<",\n        ", rest::binary>>, orig, pos, acc, count),
    do: parse_obj_next_key_ws(rest, orig, pos + 10, acc, count)

  defp finish_obj_val(<<",\n    ", rest::binary>>, orig, pos, acc, count),
    do: parse_obj_next_key_ws(rest, orig, pos + 6, acc, count)

  defp finish_obj_val(<<",\n  ", rest::binary>>, orig, pos, acc, count),
    do: parse_obj_next_key_ws(rest, orig, pos + 4, acc, count)

  defp finish_obj_val(<<?,, ?\s, ?\n, rest::binary>>, orig, pos, acc, count),
    do: parse_obj_next_key_ws(rest, orig, pos + 3, acc, count)

  defp finish_obj_val(<<?}, rest::binary>>, _orig, pos, acc, count),
    do: {finish_map(acc, count), rest, pos + 1}

  defp finish_obj_val(<<"\n  ", rest::binary>>, orig, pos, acc, count),
    do: parse_obj_rest(rest, orig, pos + 3, acc, count)

  defp finish_obj_val(rest, orig, pos, acc, count),
    do: parse_obj_rest(rest, orig, pos, acc, count)

  # Hot positive integer and Clinger exact binary64 decimal fast paths inside objects
  defp parse_pos_int_obj(<<d, rest::binary>>, acc, orig, start, len, key, obj_acc, count)
       when d in ?0..?9 and len < 18,
       do: parse_pos_int_obj(rest, acc * 10 + (d - ?0), orig, start, len + 1, key, obj_acc, count)

  defp parse_pos_int_obj(<<d, rest::binary>>, _acc, orig, start, len, key, obj_acc, count)
       when d in ?0..?9 do
    {val, after_val, next_pos} = NumberParser.parse_big_int(rest, orig, start, len + 1)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | obj_acc], count + 1)
  end

  defp parse_pos_int_obj(<<?., d, rest::binary>>, acc, orig, start, len, key, obj_acc, count)
       when d in ?0..?9 and acc <= 900_719_925_474_099,
       do:
         parse_frac_obj(rest, acc * 10 + (d - ?0), 1, orig, start + len + 2, key, obj_acc, count)

  defp parse_pos_int_obj(<<?., d, rest::binary>>, _acc, orig, start, len, key, obj_acc, count)
       when d in ?0..?9 do
    {val, after_val, next_pos} = NumberParser.parse_frac(rest, orig, start, len + 2)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | obj_acc], count + 1)
  end

  defp parse_pos_int_obj(<<e, rest::binary>>, _acc, orig, start, len, key, obj_acc, count)
       when e in [?e, ?E] do
    {val, after_val, next_pos} = NumberParser.parse_int_exp(rest, orig, start, len, e)
    parse_obj_rest(after_val, orig, next_pos, [{key, val} | obj_acc], count + 1)
  end

  defp parse_pos_int_obj(rest, acc, orig, start, len, key, obj_acc, count),
    do: finish_obj_val(rest, orig, start + len, [{key, acc} | obj_acc], count + 1)

  defp parse_frac_obj(<<d, rest::binary>>, acc, frac, orig, pos, key, obj_acc, count)
       when d in ?0..?9 and acc <= 900_719_925_474_099 and frac < 22,
       do: parse_frac_obj(rest, acc * 10 + (d - ?0), frac + 1, orig, pos + 1, key, obj_acc, count)

  defp parse_frac_obj(<<d, rest::binary>>, _acc, _frac, orig, pos, key, obj_acc, count)
       when d in ?0..?9 do
    {val, after_val, next_pos} = NumberParser.parse_frac_from(rest, orig, pos)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | obj_acc], count + 1)
  end

  defp parse_frac_obj(<<e, rest::binary>>, _acc, _frac, orig, pos, key, obj_acc, count)
       when e in [?e, ?E] do
    {val, after_val, next_pos} = NumberParser.parse_exp_from(rest, orig, pos)
    parse_obj_rest(after_val, orig, next_pos, [{key, val} | obj_acc], count + 1)
  end

  defp parse_frac_obj(rest, acc, frac, orig, pos, key, obj_acc, count) do
    val =
      if acc <= 9_007_199_254_740_992 do
        acc / elem(@pow10, frac)
      else
        NumberParser.parse_float_from!(orig, pos)
      end

    finish_obj_val(rest, orig, pos, [{key, val} | obj_acc], count + 1)
  end
end
