defmodule ElixirJSON.Parser.Array do
  @moduledoc """
  Implements a JSON Array Parser for Bitstring values
  """

  import Bitwise

  alias ElixirJSON.Parser
  alias ElixirJSON.Parser.Number, as: NumberParser
  alias ElixirJSON.Parser.Object, as: ObjectParser
  alias ElixirJSON.Parser.String, as: StringParser

  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @add60_7 0x60606060606060
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C

  @pow10 {1.0, 1.0e1, 1.0e2, 1.0e3, 1.0e4, 1.0e5, 1.0e6, 1.0e7, 1.0e8, 1.0e9, 1.0e10, 1.0e11,
          1.0e12, 1.0e13, 1.0e14, 1.0e15, 1.0e16, 1.0e17, 1.0e18, 1.0e19, 1.0e20, 1.0e21, 1.0e22}

  @doc """
  parses a valid JSON array value, returns its elixir list representation

  ## Examples

      iex> ElixirJSON.Parser.Array.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ElixirJSON.Parser.Array.parse "[1, 2 "
      {:error, :unexpected_end_of_buffer}

      iex> ElixirJSON.Parser.Array.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ElixirJSON.Parser.Array.parse "[] lala"
      {:ok, [], " lala"}

      iex> ElixirJSON.Parser.Array.parse "[]"
      {:ok, [], ""}

      iex> ElixirJSON.Parser.Array.parse "[\\\"foo\\\", 1, 2, 1.5] lala"
      {:ok, ["foo", 1, 2, 1.5], " lala"}
  """
  defdelegate parse(json), to: Parser, as: :parse_array

  @doc false
  def parse_arr_start(<<?", rest::binary>>, orig, pos),
    do: scan_str_arr(rest, orig, pos + 1, 0, [])

  def parse_arr_start(<<?{, rest::binary>>, orig, pos) do
    {val, after_val, next_pos} = ObjectParser.parse_obj_start(rest, orig, pos + 1)
    parse_arr_rest(after_val, orig, next_pos, [val])
  end

  def parse_arr_start(<<?], rest::binary>>, _orig, pos), do: {[], rest, pos + 1}

  def parse_arr_start(<<"\n    ", rest::binary>>, orig, pos),
    do: parse_arr_start_ws(rest, orig, pos + 5)

  def parse_arr_start(<<"\n  ", rest::binary>>, orig, pos),
    do: parse_arr_start_ws(rest, orig, pos + 3)

  def parse_arr_start(<<ws, rest::binary>>, orig, pos) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_start_ws(rest, orig, pos + 1)

  def parse_arr_start(<<>>, _orig, _pos), do: throw(:unexpected_end_of_buffer)
  def parse_arr_start(bin, orig, pos), do: parse_arr_val(bin, orig, pos, [])

  defp parse_arr_start_ws(<<"    ", rest::binary>>, orig, pos),
    do: parse_arr_start_ws(rest, orig, pos + 4)

  defp parse_arr_start_ws(<<"  ", rest::binary>>, orig, pos),
    do: parse_arr_start_ws(rest, orig, pos + 2)

  defp parse_arr_start_ws(<<ws, rest::binary>>, orig, pos) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_start_ws(rest, orig, pos + 1)

  defp parse_arr_start_ws(<<?], rest::binary>>, _orig, pos), do: {[], rest, pos + 1}
  defp parse_arr_start_ws(<<>>, _orig, _pos), do: throw(:unexpected_end_of_buffer)
  defp parse_arr_start_ws(bin, orig, pos), do: parse_arr_val(bin, orig, pos, [])

  defp parse_arr_val(<<?", rest::binary>>, orig, pos, acc),
    do: scan_str_arr(rest, orig, pos + 1, 0, acc)

  defp parse_arr_val(<<?{, rest::binary>>, orig, pos, acc) do
    {val, after_val, next_pos} = ObjectParser.parse_obj_start(rest, orig, pos + 1)
    parse_arr_rest(after_val, orig, next_pos, [val | acc])
  end

  defp parse_arr_val(<<?[, rest::binary>>, orig, pos, acc) do
    {val, after_val, next_pos} = parse_arr_start(rest, orig, pos + 1)
    parse_arr_rest(after_val, orig, next_pos, [val | acc])
  end

  defp parse_arr_val(<<d, rest::binary>>, orig, pos, acc) when d in ?1..?9,
    do: parse_pos_int_arr(rest, d - ?0, orig, pos, 1, acc)

  defp parse_arr_val(<<?0, ?., d, rest::binary>>, orig, pos, acc) when d in ?0..?9,
    do: parse_frac_arr(rest, d - ?0, 1, orig, pos, 3, acc)

  defp parse_arr_val(<<?0, e, rest::binary>>, orig, pos, acc) when e in [?e, ?E] do
    {val, after_val, next_pos} = NumberParser.parse_int_exp(rest, orig, pos, 1, e)
    parse_arr_rest(after_val, orig, next_pos, [val | acc])
  end

  defp parse_arr_val(<<?0, rest::binary>>, orig, pos, acc),
    do: finish_arr_val(rest, orig, pos + 1, [0 | acc])

  defp parse_arr_val(<<?-, ?0, rest::binary>>, orig, pos, acc) do
    {val, after_val, next_pos} = NumberParser.parse_neg_zero(rest, orig, pos)
    finish_arr_val(after_val, orig, next_pos, [val | acc])
  end

  defp parse_arr_val(<<?-, d, rest::binary>>, orig, pos, acc) when d in ?1..?9 do
    {val, after_val, next_pos} = NumberParser.parse_neg_int(rest, d - ?0, orig, pos, 2)
    finish_arr_val(after_val, orig, next_pos, [val | acc])
  end

  defp parse_arr_val(<<?t, ?r, ?u, ?e, rest::binary>>, orig, pos, acc),
    do: parse_arr_rest(rest, orig, pos + 4, [true | acc])

  defp parse_arr_val(<<?f, ?a, ?l, ?s, ?e, rest::binary>>, orig, pos, acc),
    do: parse_arr_rest(rest, orig, pos + 5, [false | acc])

  defp parse_arr_val(<<?n, ?u, ?l, ?l, rest::binary>>, orig, pos, acc),
    do: parse_arr_rest(rest, orig, pos + 4, [nil | acc])

  defp parse_arr_val(<<"    ", rest::binary>>, orig, pos, acc),
    do: parse_arr_val_ws(rest, orig, pos + 4, acc)

  defp parse_arr_val(<<ws, rest::binary>>, orig, pos, acc) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_val_ws(rest, orig, pos + 1, acc)

  defp parse_arr_val(<<>>, _orig, _pos, _acc), do: throw(:unexpected_end_of_buffer)
  defp parse_arr_val(other, _orig, _pos, _acc), do: throw({:unexpected_token, other})

  defp parse_arr_val_ws(<<"    ", rest::binary>>, orig, pos, acc),
    do: parse_arr_val_ws(rest, orig, pos + 4, acc)

  defp parse_arr_val_ws(<<"  ", rest::binary>>, orig, pos, acc),
    do: parse_arr_val_ws(rest, orig, pos + 2, acc)

  defp parse_arr_val_ws(<<ws, rest::binary>>, orig, pos, acc) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_val_ws(rest, orig, pos + 1, acc)

  defp parse_arr_val_ws(bin, orig, pos, acc), do: parse_arr_val(bin, orig, pos, acc)

  defp parse_arr_rest(<<",\n        ", rest::binary>>, orig, pos, acc),
    do: parse_arr_val_ws(rest, orig, pos + 10, acc)

  defp parse_arr_rest(<<",\n    ", rest::binary>>, orig, pos, acc),
    do: parse_arr_val_ws(rest, orig, pos + 6, acc)

  defp parse_arr_rest(<<",\n  ", rest::binary>>, orig, pos, acc),
    do: parse_arr_val_ws(rest, orig, pos + 4, acc)

  defp parse_arr_rest(<<?,, rest::binary>>, orig, pos, acc),
    do: parse_arr_val(rest, orig, pos + 1, acc)

  defp parse_arr_rest(<<?], rest::binary>>, _orig, pos, acc),
    do: {finish_arr(acc), rest, pos + 1}

  defp parse_arr_rest(<<"    ", rest::binary>>, orig, pos, acc),
    do: parse_arr_rest(rest, orig, pos + 4, acc)

  defp parse_arr_rest(<<"  ", rest::binary>>, orig, pos, acc),
    do: parse_arr_rest(rest, orig, pos + 2, acc)

  defp parse_arr_rest(<<ws, rest::binary>>, orig, pos, acc) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_rest(rest, orig, pos + 1, acc)

  defp parse_arr_rest(<<>>, _orig, _pos, _acc), do: throw(:unexpected_end_of_buffer)
  defp parse_arr_rest(other, _orig, _pos, _acc), do: throw({:unexpected_token, other})

  @compile {:inline, finish_arr: 1, finish_arr_lo: 6, finish_arr_hi: 7}
  defp finish_arr([a]), do: [a]
  defp finish_arr([b, a]), do: [a, b]
  defp finish_arr([c, b, a]), do: [a, b, c]
  defp finish_arr([d, c, b, a]), do: [a, b, c, d]
  defp finish_arr(acc), do: :lists.reverse(acc)

  defp scan_str_arr(<<w::56, rest::binary>> = bin, orig, start, len, acc) do
    if (w &&& @high7) == 0 do
      ok_q = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = w + @add60_7 &&& bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (ok_q &&& ok_b) == @high7 ->
          scan_str_arr(rest, orig, start, len + 7, acc)

        ok_q < ok_b and ok_q < 0x80808080000000 ->
          finish_arr_lo(bin, ok_q, orig, start, len, acc)

        ok_q < ok_b ->
          finish_arr_hi(bin, rest, ok_q, orig, start, len, acc)

        true ->
          scan_str_arr_tail(bin, orig, start, len, acc)
      end
    else
      scan_str_arr_tail(bin, orig, start, len, acc)
    end
  end

  defp scan_str_arr(bin, orig, start, len, acc),
    do: scan_str_arr_tail(bin, orig, start, len, acc)

  defp finish_arr_lo(bin, ok_q, orig, start, len, acc) do
    cond do
      ok_q < 0x80000000000000 ->
        <<_::8, after_q::binary>> = bin
        finish_arr_val(after_q, orig, start + len + 1, [binary_part(orig, start, len) | acc])

      ok_q < 0x80800000000000 ->
        <<_::16, after_q::binary>> = bin
        finish_arr_val(after_q, orig, start + len + 2, [binary_part(orig, start, len + 1) | acc])

      ok_q < 0x80808000000000 ->
        <<_::24, after_q::binary>> = bin
        finish_arr_val(after_q, orig, start + len + 3, [binary_part(orig, start, len + 2) | acc])

      true ->
        <<_::32, after_q::binary>> = bin
        finish_arr_val(after_q, orig, start + len + 4, [binary_part(orig, start, len + 3) | acc])
    end
  end

  defp finish_arr_hi(bin, rest, ok_q, orig, start, len, acc) do
    cond do
      ok_q < 0x80808080800000 ->
        <<_::40, after_q::binary>> = bin
        finish_arr_val(after_q, orig, start + len + 5, [binary_part(orig, start, len + 4) | acc])

      ok_q < 0x80808080808000 ->
        <<_::48, after_q::binary>> = bin
        finish_arr_val(after_q, orig, start + len + 6, [binary_part(orig, start, len + 5) | acc])

      true ->
        finish_arr_val(rest, orig, start + len + 7, [binary_part(orig, start, len + 6) | acc])
    end
  end

  defp scan_str_arr_tail(<<c, rest::binary>>, orig, start, len, acc)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_str_arr_tail(rest, orig, start, len + 1, acc)

  defp scan_str_arr_tail(<<c, _::binary>> = bin, orig, start, len, acc) when c >= 0x80 do
    {val, after_val, next_pos} = StringParser.scan_utf8(bin, orig, start, len)
    finish_arr_val(after_val, orig, next_pos, [val | acc])
  end

  defp scan_str_arr_tail(<<?", rest::binary>>, orig, start, len, acc),
    do: finish_arr_val(rest, orig, start + len + 1, [binary_part(orig, start, len) | acc])

  defp scan_str_arr_tail(<<?\\, rest::binary>>, orig, start, len, acc) do
    {val, after_val, next_pos} = StringParser.scan_escaped(rest, orig, start, len)
    finish_arr_val(after_val, orig, next_pos, [val | acc])
  end

  defp scan_str_arr_tail(<<>>, _orig, _start, _len, _acc), do: throw(:unexpected_end_of_buffer)
  defp scan_str_arr_tail(other, _orig, _start, _len, _acc), do: throw({:unexpected_token, other})

  defp finish_arr_val(<<?,, ?", rest::binary>>, orig, pos, acc),
    do: scan_str_arr(rest, orig, pos + 2, 0, acc)

  defp finish_arr_val(<<?], rest::binary>>, _orig, pos, acc),
    do: {finish_arr(acc), rest, pos + 1}

  defp finish_arr_val(rest, orig, pos, acc),
    do: parse_arr_rest(rest, orig, pos, acc)

  defp parse_pos_int_arr(<<d, rest::binary>>, acc, orig, start, len, arr_acc)
       when d in ?0..?9 and len < 18,
       do: parse_pos_int_arr(rest, acc * 10 + (d - ?0), orig, start, len + 1, arr_acc)

  defp parse_pos_int_arr(<<d, rest::binary>>, _acc, orig, start, len, arr_acc) when d in ?0..?9 do
    {val, after_val, next_pos} = NumberParser.parse_big_int(rest, orig, start, len + 1)
    finish_arr_val(after_val, orig, next_pos, [val | arr_acc])
  end

  defp parse_pos_int_arr(<<?., d, rest::binary>>, acc, orig, start, len, arr_acc)
       when d in ?0..?9 and acc <= 900_719_925_474_099,
       do: parse_frac_arr(rest, acc * 10 + (d - ?0), 1, orig, start, len + 2, arr_acc)

  defp parse_pos_int_arr(<<?., d, rest::binary>>, _acc, orig, start, len, arr_acc)
       when d in ?0..?9 do
    {val, after_val, next_pos} = NumberParser.parse_frac(rest, orig, start, len + 2)
    finish_arr_val(after_val, orig, next_pos, [val | arr_acc])
  end

  defp parse_pos_int_arr(<<e, rest::binary>>, _acc, orig, start, len, arr_acc)
       when e in [?e, ?E] do
    {val, after_val, next_pos} = NumberParser.parse_int_exp(rest, orig, start, len, e)
    parse_arr_rest(after_val, orig, next_pos, [val | arr_acc])
  end

  defp parse_pos_int_arr(rest, acc, orig, start, len, arr_acc),
    do: finish_arr_val(rest, orig, start + len, [acc | arr_acc])

  defp parse_frac_arr(<<d, rest::binary>>, acc, frac, orig, start, len, arr_acc)
       when d in ?0..?9 and acc <= 900_719_925_474_099 and frac < 22,
       do: parse_frac_arr(rest, acc * 10 + (d - ?0), frac + 1, orig, start, len + 1, arr_acc)

  defp parse_frac_arr(<<d, rest::binary>>, _acc, _frac, orig, start, len, arr_acc)
       when d in ?0..?9 do
    {val, after_val, next_pos} = NumberParser.parse_frac(rest, orig, start, len + 1)
    finish_arr_val(after_val, orig, next_pos, [val | arr_acc])
  end

  defp parse_frac_arr(<<e, rest::binary>>, _acc, _frac, orig, start, len, arr_acc)
       when e in [?e, ?E] do
    {val, after_val, next_pos} = NumberParser.parse_exp_sign(rest, orig, start, len + 1)
    parse_arr_rest(after_val, orig, next_pos, [val | arr_acc])
  end

  defp parse_frac_arr(rest, acc, frac, orig, start, len, arr_acc) do
    val =
      if acc <= 9_007_199_254_740_992 do
        acc / elem(@pow10, frac)
      else
        NumberParser.parse_float!(binary_part(orig, start, len))
      end

    finish_arr_val(rest, orig, start + len, [val | arr_acc])
  end
end
