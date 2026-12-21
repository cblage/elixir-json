defmodule ElixirJSON.Parser do
  @moduledoc """
  Implements a JSON Parser for Bitstring values
  """

  import Bitwise

  alias ElixirJSON.Parser.Number, as: NumberParser
  alias ElixirJSON.Parser.String, as: StringParser

  # Borrow-free 56-bit (7-byte) SWAR constants fit inside a 60-bit BEAM fixnum.
  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @add60_7 0x60606060606060
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C

  # Exact IEEE 754 binary64 powers of 10 (10^0..10^22 are exact in binary64).
  @pow10 {1.0, 1.0e1, 1.0e2, 1.0e3, 1.0e4, 1.0e5, 1.0e6, 1.0e7, 1.0e8, 1.0e9, 1.0e10, 1.0e11,
          1.0e12, 1.0e13, 1.0e14, 1.0e15, 1.0e16, 1.0e17, 1.0e18, 1.0e19, 1.0e20, 1.0e21, 1.0e22}

  @doc """
  parses a valid JSON value, returns its elixir representation

  ## Examples

      iex> ElixirJSON.Parser.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ElixirJSON.Parser.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ElixirJSON.Parser.parse "-hello"
      {:error, {:unexpected_token, "-hello"}}

      iex> ElixirJSON.Parser.parse "129245"
      {:ok, 129245, ""}

      iex> ElixirJSON.Parser.parse "7.something"
      {:ok, 7, ".something"}

      iex> ElixirJSON.Parser.parse "-88.22suffix"
      {:ok, -88.22, "suffix"}

      iex> ElixirJSON.Parser.parse "-12e4and then some"
      {:ok, -1.2e+5, "and then some"}

      iex> ElixirJSON.Parser.parse "7842490016E-12-and more"
      {:ok, 7.842490016e-3, "-and more"}

      iex> ElixirJSON.Parser.parse "null"
      {:ok, nil, ""}

      iex> ElixirJSON.Parser.parse "false"
      {:ok, false, ""}

      iex> ElixirJSON.Parser.parse "true"
      {:ok, true, ""}

      iex> ElixirJSON.Parser.parse "\\\"7.something\\\""
      {:ok, "7.something", ""}

      iex> ElixirJSON.Parser.parse "\\\"-88.22suffix\\\" foo bar"
      {:ok, "-88.22suffix", " foo bar"}

      iex> ElixirJSON.Parser.parse "\\\"star -> \\\\u272d <- star\\\""
      {:ok, "star -> ✭ <- star", ""}

      iex> ElixirJSON.Parser.parse "[]"
      {:ok, [], ""}

      iex> ElixirJSON.Parser.parse "[\\\"foo\\\", 1, 2, 1.5] lala"
      {:ok, ["foo", 1, 2, 1.5], " lala"}

      iex> ElixirJSON.Parser.parse "{\\\"result\\\": \\\"this will be a elixir result\\\"} lalal"
      {:ok, Enum.into([{"result", "this will be a elixir result"}], Map.new), " lalal"}
  """
  def parse(bin) when is_binary(bin) do
    run_partial(bin, &parse_value_strict(&1, &1, 0))
  end

  def parse(bitstring), do: {:error, {:unexpected_token, bitstring}}

  @doc false
  @spec decode(binary) :: {:ok, term} | {:error, term}
  def decode(bin) when is_binary(bin) do
    {val, rest, _pos} = parse_value(bin, bin, 0)
    finish_decode(rest, val)
  catch
    :throw, reason -> {:error, reason}
  end

  def decode(bitstring), do: {:error, {:unexpected_token, bitstring}}

  @doc false
  @spec decode!(binary) :: term
  def decode!(bin) when is_binary(bin) do
    {val, rest, _pos} = parse_value(bin, bin, 0)
    finish_decode!(rest, val)
  catch
    :throw, :unexpected_end_of_buffer ->
      raise ElixirJSON.Decoder.UnexpectedEndOfBufferError

    :throw, {:unexpected_token, token} ->
      raise ElixirJSON.Decoder.UnexpectedTokenError, token: token
  end

  @doc false
  def parse_array(<<?[, rest::binary>> = bin) do
    run_partial(bin, fn _ -> parse_arr_start(rest, bin, 1) end)
  end

  def parse_array(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse_array(other), do: {:error, {:unexpected_token, other}}

  @doc false
  def parse_object(<<?{, rest::binary>> = bin) do
    run_partial(bin, fn _ -> parse_obj_start(rest, bin, 1) end)
  end

  def parse_object(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse_object(other), do: {:error, {:unexpected_token, other}}

  @doc false
  def parse_string(<<?", rest::binary>> = bin) do
    run_partial(bin, fn _ -> scan_str_ret(rest, bin, 1, 0) end)
  end

  def parse_string(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse_string(other), do: {:error, {:unexpected_token, other}}

  @doc false
  def parse_number(bin), do: NumberParser.parse_token(bin)

  defp run_partial(bin, fun) do
    {val, rest, _pos} = fun.(bin)
    {:ok, val, rest}
  catch
    :throw, reason -> {:error, reason}
  end

  defp finish_decode(<<ws, rest::binary>>, val) when ws in [?\s, ?\n, ?\r, ?\t],
    do: finish_decode(rest, val)

  defp finish_decode(<<>>, val), do: {:ok, val}
  defp finish_decode(other, _val), do: {:error, {:unexpected_token, other}}

  defp finish_decode!(<<ws, rest::binary>>, val) when ws in [?\s, ?\n, ?\r, ?\t],
    do: finish_decode!(rest, val)

  defp finish_decode!(<<>>, val), do: val

  defp finish_decode!(other, _val),
    do: raise(ElixirJSON.Decoder.UnexpectedTokenError, token: other)

  # Top-level value dispatch (parse_value skips leading whitespace; parse_value_strict does not).
  defp parse_value(<<ws, rest::binary>>, orig, pos) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_value(rest, orig, pos + 1)

  defp parse_value(bin, orig, pos), do: parse_value_strict(bin, orig, pos)

  defp parse_value_strict(<<?", rest::binary>>, orig, pos),
    do: scan_str_ret(rest, orig, pos + 1, 0)

  defp parse_value_strict(<<?{, rest::binary>>, orig, pos),
    do: parse_obj_start(rest, orig, pos + 1)

  defp parse_value_strict(<<?[, rest::binary>>, orig, pos),
    do: parse_arr_start(rest, orig, pos + 1)

  defp parse_value_strict(<<?t, ?r, ?u, ?e, rest::binary>>, _orig, pos), do: {true, rest, pos + 4}

  defp parse_value_strict(<<?f, ?a, ?l, ?s, ?e, rest::binary>>, _orig, pos),
    do: {false, rest, pos + 5}

  defp parse_value_strict(<<?n, ?u, ?l, ?l, rest::binary>>, _orig, pos), do: {nil, rest, pos + 4}

  defp parse_value_strict(<<?-, ?0, rest::binary>>, orig, pos),
    do: NumberParser.parse_neg_zero(rest, orig, pos)

  defp parse_value_strict(<<?-, d, rest::binary>>, orig, pos) when d in ?1..?9,
    do: NumberParser.parse_neg_int(rest, d - ?0, orig, pos, 2)

  defp parse_value_strict(<<?0, rest::binary>>, orig, pos),
    do: NumberParser.parse_zero(rest, orig, pos)

  defp parse_value_strict(<<d, rest::binary>>, orig, pos) when d in ?1..?9,
    do: NumberParser.parse_pos_int(rest, d - ?0, orig, pos, 1)

  defp parse_value_strict(<<>>, _orig, _pos), do: throw(:unexpected_end_of_buffer)
  defp parse_value_strict(other, _orig, _pos), do: throw({:unexpected_token, other})

  # Arrays
  defp parse_arr_start(<<?", rest::binary>>, orig, pos),
    do: scan_str_arr(rest, orig, pos + 1, 0, [])

  defp parse_arr_start(<<?{, rest::binary>>, orig, pos) do
    {val, after_val, next_pos} = parse_obj_start(rest, orig, pos + 1)
    parse_arr_rest(after_val, orig, next_pos, [val])
  end

  defp parse_arr_start(<<?], rest::binary>>, _orig, pos), do: {[], rest, pos + 1}

  defp parse_arr_start(<<"\n    ", rest::binary>>, orig, pos),
    do: parse_arr_start_ws(rest, orig, pos + 5)

  defp parse_arr_start(<<"\n  ", rest::binary>>, orig, pos),
    do: parse_arr_start_ws(rest, orig, pos + 3)

  defp parse_arr_start(<<ws, rest::binary>>, orig, pos) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_start_ws(rest, orig, pos + 1)

  defp parse_arr_start(<<>>, _orig, _pos), do: throw(:unexpected_end_of_buffer)
  defp parse_arr_start(bin, orig, pos), do: parse_arr_val(bin, orig, pos, [])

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
    {val, after_val, next_pos} = parse_obj_start(rest, orig, pos + 1)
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

  @compile {:inline, finish_arr: 1}
  defp finish_arr([a]), do: [a]
  defp finish_arr([b, a]), do: [a, b]
  defp finish_arr([c, b, a]), do: [a, b, c]
  defp finish_arr([d, c, b, a]), do: [a, b, c, d]
  defp finish_arr(acc), do: :lists.reverse(acc)

  # Objects (track count to skip :lists.reverse when all keys are distinct)
  defp parse_obj_start(<<?", rest::binary>>, orig, pos),
    do: scan_str_key(rest, orig, pos + 1, 0, [], 0)

  defp parse_obj_start(<<?}, rest::binary>>, _orig, pos), do: {%{}, rest, pos + 1}

  defp parse_obj_start(<<"\n    ", rest::binary>>, orig, pos),
    do: parse_obj_start_ws(rest, orig, pos + 5)

  defp parse_obj_start(<<"\n  ", rest::binary>>, orig, pos),
    do: parse_obj_start_ws(rest, orig, pos + 3)

  defp parse_obj_start(<<ws, rest::binary>>, orig, pos) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_obj_start_ws(rest, orig, pos + 1)

  defp parse_obj_start(<<>>, _orig, _pos), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_start(other, _orig, _pos), do: throw({:unexpected_token, other})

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
    {val, after_val, next_pos} = parse_arr_start(rest, orig, pos + 1)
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
            finish_arr_lo: 6,
            finish_arr_hi: 7}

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
          scan_str_obj_tail(bin, orig, start, len, key, acc, count)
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

  defp scan_str_obj_tail(<<?\\, rest::binary>>, orig, start, len, key, acc, count) do
    {val, after_val, next_pos} = StringParser.scan_escaped(rest, orig, start, len)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | acc], count + 1)
  end

  defp scan_str_obj_tail(<<>>, _orig, _start, _len, _key, _acc, _count),
    do: throw(:unexpected_end_of_buffer)

  defp scan_str_obj_tail(other, _orig, _start, _len, _key, _acc, _count),
    do: throw({:unexpected_token, other})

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

  defp scan_str_ret(<<w::56, rest::binary>> = bin, orig, start, len) do
    if (w &&& @high7) == 0 do
      if (w + @add60_7 &&& bxor(w, @quot7) + @low7 &&& bxor(w, @bslh7) + @low7 &&& @high7) ==
           @high7 do
        scan_str_ret(rest, orig, start, len + 7)
      else
        scan_str_ret_tail(bin, orig, start, len)
      end
    else
      scan_str_ret_tail(bin, orig, start, len)
    end
  end

  defp scan_str_ret(bin, orig, start, len), do: scan_str_ret_tail(bin, orig, start, len)

  defp scan_str_ret_tail(<<c, rest::binary>>, orig, start, len)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_str_ret_tail(rest, orig, start, len + 1)

  defp scan_str_ret_tail(<<c, _::binary>> = bin, orig, start, len) when c >= 0x80,
    do: StringParser.scan_utf8(bin, orig, start, len)

  defp scan_str_ret_tail(<<?", rest::binary>>, orig, start, len),
    do: {binary_part(orig, start, len), rest, start + len + 1}

  defp scan_str_ret_tail(<<?\\, rest::binary>>, orig, start, len),
    do: StringParser.scan_escaped(rest, orig, start, len)

  defp scan_str_ret_tail(<<>>, _orig, _start, _len), do: throw(:unexpected_end_of_buffer)
  defp scan_str_ret_tail(other, _orig, _start, _len), do: throw({:unexpected_token, other})

  # Hot positive integer and Clinger exact binary64 decimal fast paths inside objects/arrays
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
