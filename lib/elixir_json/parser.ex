defmodule ElixirJSON.Parser do
  @moduledoc """
  Implements a JSON Parser for Bitstring values
  """

  import Bitwise

  # 56-bit (7-byte) SWAR constants fit inside a 60-bit BEAM fixnum without heap allocation.
  @ones7 0x01010101010101
  @high7 0x80808080808080
  @ctrl7 0x20202020202020
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C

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
    case :unicode.characters_to_binary(bin) do
      ^bin ->
        decode_verified(bin)

      {:error, _valid_prefix, bad_rest} ->
        decode_with_invalid_utf8(bin, bad_rest)

      {:incomplete, _valid_prefix, bad_rest} ->
        decode_with_invalid_utf8(bin, bad_rest)
    end
  end

  def decode(bitstring), do: {:error, {:unexpected_token, bitstring}}

  @doc false
  @spec decode!(binary) :: term
  def decode!(bin) when is_binary(bin) do
    case :unicode.characters_to_binary(bin) do
      ^bin ->
        {val, rest, _pos} = parse_value(bin, bin, 0)
        finish_decode!(rest, val)

      {:error, _valid_prefix, bad_rest} ->
        raise_decode_error(decode_with_invalid_utf8(bin, bad_rest))

      {:incomplete, _valid_prefix, bad_rest} ->
        raise_decode_error(decode_with_invalid_utf8(bin, bad_rest))
    end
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
    run_partial(bin, fn _ -> scan_str_ret_swar(rest, bin, 1, 0) end)
  end

  def parse_string(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse_string(other), do: {:error, {:unexpected_token, other}}

  @doc false
  def parse_number(<<?-, d, rest::binary>> = bin) when d in ?0..?9 do
    run_number(fn -> parse_neg_digit(d, rest, bin, 0) end)
  end

  def parse_number(<<?-, rest::binary>>) do
    if rest == <<>>,
      do: {:error, :unexpected_end_of_buffer},
      else: {:error, {:unexpected_token, rest}}
  end

  def parse_number(<<d, rest::binary>> = bin) when d in ?0..?9 do
    run_number(fn -> parse_pos_digit(d, rest, bin, 0) end)
  end

  def parse_number(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse_number(other), do: {:error, {:unexpected_token, other}}

  defp decode_verified(bin) do
    {val, rest, _pos} = parse_value(bin, bin, 0)
    finish_decode(rest, val)
  catch
    :throw, reason -> {:error, reason}
  end

  defp decode_with_invalid_utf8(bin, bad_rest) do
    {_val, _rest, _end_pos} = parse_value(bin, bin, 0)
    {:error, {:unexpected_token, bad_rest}}
  catch
    :throw, :unexpected_end_of_buffer -> {:error, :unexpected_end_of_buffer}
    :throw, {:unexpected_token, token} -> {:error, {:unexpected_token, token}}
  end

  defp raise_decode_error({:error, :unexpected_end_of_buffer}) do
    raise ElixirJSON.Decoder.UnexpectedEndOfBufferError
  end

  defp raise_decode_error({:error, {:unexpected_token, token}}) do
    raise ElixirJSON.Decoder.UnexpectedTokenError, token: token
  end

  defp run_partial(bin, fun) do
    case :unicode.characters_to_binary(bin) do
      ^bin ->
        {val, rest, _pos} = fun.(bin)
        {:ok, val, rest}

      {:error, valid_prefix, bad_rest} ->
        run_partial_checked(bin, fun, byte_size(valid_prefix), bad_rest)

      {:incomplete, valid_prefix, bad_rest} ->
        run_partial_checked(bin, fun, byte_size(valid_prefix), bad_rest)
    end
  catch
    :throw, reason -> {:error, reason}
  end

  defp run_partial_checked(bin, fun, valid_len, bad_rest) do
    {val, rest, end_pos} = fun.(bin)

    if end_pos <= valid_len do
      {:ok, val, rest}
    else
      {:error, {:unexpected_token, bad_rest}}
    end
  end

  defp run_number(fun) do
    {val, rest, _pos} = fun.()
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
    do: scan_str_ret_swar(rest, orig, pos + 1, 0)

  defp parse_value_strict(<<?{, rest::binary>>, orig, pos),
    do: parse_obj_start(rest, orig, pos + 1)

  defp parse_value_strict(<<?[, rest::binary>>, orig, pos),
    do: parse_arr_start(rest, orig, pos + 1)

  defp parse_value_strict(<<?t, ?r, ?u, ?e, rest::binary>>, _orig, pos), do: {true, rest, pos + 4}

  defp parse_value_strict(<<?f, ?a, ?l, ?s, ?e, rest::binary>>, _orig, pos),
    do: {false, rest, pos + 5}

  defp parse_value_strict(<<?n, ?u, ?l, ?l, rest::binary>>, _orig, pos), do: {nil, rest, pos + 4}

  defp parse_value_strict(<<?-, d, rest::binary>>, orig, pos) when d in ?0..?9,
    do: parse_neg_digit(d, rest, orig, pos)

  defp parse_value_strict(<<d, rest::binary>>, orig, pos) when d in ?0..?9,
    do: parse_pos_digit(d, rest, orig, pos)

  defp parse_value_strict(<<>>, _orig, _pos), do: throw(:unexpected_end_of_buffer)
  defp parse_value_strict(other, _orig, _pos), do: throw({:unexpected_token, other})

  # Arrays
  defp parse_arr_start(<<ws, rest::binary>>, orig, pos) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_start(rest, orig, pos + 1)

  defp parse_arr_start(<<?], rest::binary>>, _orig, pos), do: {[], rest, pos + 1}
  defp parse_arr_start(<<>>, _orig, _pos), do: throw(:unexpected_end_of_buffer)
  defp parse_arr_start(bin, orig, pos), do: parse_arr_val(bin, orig, pos, [])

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

  defp parse_arr_val(<<?0, ?., d, rest::binary>>, orig, pos, acc) when d in ?0..?9,
    do: parse_frac_arr(rest, orig, pos, 3, acc)

  defp parse_arr_val(<<?0, e, rest::binary>>, orig, pos, acc) when e in [?e, ?E] do
    {val, after_val, next_pos} = parse_int_exp(rest, orig, pos, 1, e)
    parse_arr_rest(after_val, orig, next_pos, [val | acc])
  end

  defp parse_arr_val(<<?0, rest::binary>>, orig, pos, acc),
    do: finish_arr_val(rest, orig, pos + 1, [0 | acc])

  defp parse_arr_val(<<d, rest::binary>>, orig, pos, acc) when d in ?1..?9,
    do: parse_pos_int_arr(rest, d - ?0, orig, pos, 1, acc)

  defp parse_arr_val(<<?-, d, rest::binary>>, orig, pos, acc) when d in ?0..?9 do
    {val, after_val, next_pos} = parse_neg_digit(d, rest, orig, pos)
    finish_arr_val(after_val, orig, next_pos, [val | acc])
  end

  defp parse_arr_val(<<?t, ?r, ?u, ?e, rest::binary>>, orig, pos, acc),
    do: parse_arr_rest(rest, orig, pos + 4, [true | acc])

  defp parse_arr_val(<<?f, ?a, ?l, ?s, ?e, rest::binary>>, orig, pos, acc),
    do: parse_arr_rest(rest, orig, pos + 5, [false | acc])

  defp parse_arr_val(<<?n, ?u, ?l, ?l, rest::binary>>, orig, pos, acc),
    do: parse_arr_rest(rest, orig, pos + 4, [nil | acc])

  defp parse_arr_val(<<ws, rest::binary>>, orig, pos, acc) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_val(rest, orig, pos + 1, acc)

  defp parse_arr_val(<<>>, _orig, _pos, _acc), do: throw(:unexpected_end_of_buffer)
  defp parse_arr_val(other, _orig, _pos, _acc), do: throw({:unexpected_token, other})

  defp parse_arr_rest(<<?,, rest::binary>>, orig, pos, acc),
    do: parse_arr_val(rest, orig, pos + 1, acc)

  defp parse_arr_rest(<<?], rest::binary>>, _orig, pos, acc),
    do: {:lists.reverse(acc), rest, pos + 1}

  defp parse_arr_rest(<<ws, rest::binary>>, orig, pos, acc) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_arr_rest(rest, orig, pos + 1, acc)

  defp parse_arr_rest(<<>>, _orig, _pos, _acc), do: throw(:unexpected_end_of_buffer)
  defp parse_arr_rest(other, _orig, _pos, _acc), do: throw({:unexpected_token, other})

  # Objects
  defp parse_obj_start(<<?", rest::binary>>, orig, pos),
    do: scan_str_key(rest, orig, pos + 1, 0, [])

  defp parse_obj_start(<<?}, rest::binary>>, _orig, pos), do: {%{}, rest, pos + 1}

  defp parse_obj_start(<<ws, rest::binary>>, orig, pos) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_obj_start(rest, orig, pos + 1)

  defp parse_obj_start(<<>>, _orig, _pos), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_start(other, _orig, _pos), do: throw({:unexpected_token, other})

  defp parse_obj_next_key(<<?", rest::binary>>, orig, pos, acc),
    do: scan_str_key(rest, orig, pos + 1, 0, acc)

  defp parse_obj_next_key(<<ws, rest::binary>>, orig, pos, acc) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_obj_next_key(rest, orig, pos + 1, acc)

  defp parse_obj_next_key(<<>>, _orig, _pos, _acc), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_next_key(other, _orig, _pos, _acc), do: throw({:unexpected_token, other})

  defp parse_colon(<<?:, rest::binary>>, orig, pos, key, acc),
    do: parse_obj_val(rest, orig, pos + 1, key, acc)

  defp parse_colon(<<ws, rest::binary>>, orig, pos, key, acc) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_colon(rest, orig, pos + 1, key, acc)

  defp parse_colon(<<>>, _orig, _pos, _key, _acc), do: throw(:unexpected_end_of_buffer)
  defp parse_colon(other, _orig, _pos, _key, _acc), do: throw({:unexpected_token, other})

  defp parse_obj_val(<<?", rest::binary>>, orig, pos, key, acc),
    do: scan_str_obj(rest, orig, pos + 1, 0, key, acc)

  defp parse_obj_val(<<?0, ?., d, rest::binary>>, orig, pos, key, acc) when d in ?0..?9,
    do: parse_frac_obj(rest, orig, pos, 3, key, acc)

  defp parse_obj_val(<<?0, e, rest::binary>>, orig, pos, key, acc) when e in [?e, ?E] do
    {val, after_val, next_pos} = parse_int_exp(rest, orig, pos, 1, e)
    parse_obj_rest(after_val, orig, next_pos, [{key, val} | acc])
  end

  defp parse_obj_val(<<?0, rest::binary>>, orig, pos, key, acc),
    do: finish_obj_val(rest, orig, pos + 1, [{key, 0} | acc])

  defp parse_obj_val(<<d, rest::binary>>, orig, pos, key, acc) when d in ?1..?9,
    do: parse_pos_int_obj(rest, d - ?0, orig, pos, 1, key, acc)

  defp parse_obj_val(<<?{, rest::binary>>, orig, pos, key, acc) do
    {val, after_val, next_pos} = parse_obj_start(rest, orig, pos + 1)
    parse_obj_rest(after_val, orig, next_pos, [{key, val} | acc])
  end

  defp parse_obj_val(<<?[, rest::binary>>, orig, pos, key, acc) do
    {val, after_val, next_pos} = parse_arr_start(rest, orig, pos + 1)
    parse_obj_rest(after_val, orig, next_pos, [{key, val} | acc])
  end

  defp parse_obj_val(<<?-, d, rest::binary>>, orig, pos, key, acc) when d in ?0..?9 do
    {val, after_val, next_pos} = parse_neg_digit(d, rest, orig, pos)
    finish_obj_val(after_val, orig, next_pos, [{key, val} | acc])
  end

  defp parse_obj_val(<<?t, ?r, ?u, ?e, rest::binary>>, orig, pos, key, acc),
    do: parse_obj_rest(rest, orig, pos + 4, [{key, true} | acc])

  defp parse_obj_val(<<?f, ?a, ?l, ?s, ?e, rest::binary>>, orig, pos, key, acc),
    do: parse_obj_rest(rest, orig, pos + 5, [{key, false} | acc])

  defp parse_obj_val(<<?n, ?u, ?l, ?l, rest::binary>>, orig, pos, key, acc),
    do: parse_obj_rest(rest, orig, pos + 4, [{key, nil} | acc])

  defp parse_obj_val(<<ws, rest::binary>>, orig, pos, key, acc) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_obj_val(rest, orig, pos + 1, key, acc)

  defp parse_obj_val(<<>>, _orig, _pos, _key, _acc), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_val(other, _orig, _pos, _key, _acc), do: throw({:unexpected_token, other})

  defp parse_obj_rest(<<?,, rest::binary>>, orig, pos, acc),
    do: parse_obj_next_key(rest, orig, pos + 1, acc)

  defp parse_obj_rest(<<?}, rest::binary>>, _orig, pos, acc),
    do: {:maps.from_list(:lists.reverse(acc)), rest, pos + 1}

  defp parse_obj_rest(<<ws, rest::binary>>, orig, pos, acc) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_obj_rest(rest, orig, pos + 1, acc)

  defp parse_obj_rest(<<>>, _orig, _pos, _acc), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_rest(other, _orig, _pos, _acc), do: throw({:unexpected_token, other})

  # String scanners: safe-first short prefix -> 7-byte SWAR -> 1-byte tail.
  defp scan_str_key(<<c, rest::binary>>, orig, start, len, acc)
       when c >= 0x20 and c != ?" and c != ?\\ do
    if len == 7 do
      scan_str_key_swar(rest, orig, start, 8, acc)
    else
      scan_str_key(rest, orig, start, len + 1, acc)
    end
  end

  defp scan_str_key(<<?", rest::binary>>, orig, start, len, acc),
    do: finish_key(rest, orig, start + len + 1, binary_part(orig, start, len), acc)

  defp scan_str_key(<<?\\, rest::binary>>, orig, start, len, acc) do
    {key, after_key, next_pos} =
      parse_escape_bin(rest, orig, start + len + 1, binary_part(orig, start, len))

    parse_colon(after_key, orig, next_pos, key, acc)
  end

  defp scan_str_key(<<>>, _orig, _start, _len, _acc), do: throw(:unexpected_end_of_buffer)
  defp scan_str_key(other, _orig, _start, _len, _acc), do: throw({:unexpected_token, other})

  defp finish_key(<<?:, ?", rest::binary>>, orig, pos, key, acc),
    do: scan_str_obj(rest, orig, pos + 2, 0, key, acc)

  defp finish_key(<<?:, rest::binary>>, orig, pos, key, acc),
    do: parse_obj_val(rest, orig, pos + 1, key, acc)

  defp finish_key(rest, orig, pos, key, acc),
    do: parse_colon(rest, orig, pos, key, acc)

  defp scan_str_key_swar(<<w::56, rest::binary>> = bin, orig, start, len, acc) do
    if swar_safe7?(w) do
      scan_str_key_swar(rest, orig, start, len + 7, acc)
    else
      scan_str_key_tail(bin, orig, start, len, acc)
    end
  end

  defp scan_str_key_swar(bin, orig, start, len, acc),
    do: scan_str_key_tail(bin, orig, start, len, acc)

  defp scan_str_key_tail(<<c, rest::binary>>, orig, start, len, acc)
       when c >= 0x20 and c != ?" and c != ?\\,
       do: scan_str_key_tail(rest, orig, start, len + 1, acc)

  defp scan_str_key_tail(<<?", rest::binary>>, orig, start, len, acc),
    do: finish_key(rest, orig, start + len + 1, binary_part(orig, start, len), acc)

  defp scan_str_key_tail(<<?\\, rest::binary>>, orig, start, len, acc) do
    {key, after_key, next_pos} =
      parse_escape_bin(rest, orig, start + len + 1, binary_part(orig, start, len))

    parse_colon(after_key, orig, next_pos, key, acc)
  end

  defp scan_str_key_tail(<<>>, _orig, _start, _len, _acc), do: throw(:unexpected_end_of_buffer)
  defp scan_str_key_tail(other, _orig, _start, _len, _acc), do: throw({:unexpected_token, other})

  defp scan_str_obj(<<c, rest::binary>>, orig, start, len, key, acc)
       when c >= 0x20 and c != ?" and c != ?\\ do
    if len == 7 do
      scan_str_obj_swar(rest, orig, start, 8, key, acc)
    else
      scan_str_obj(rest, orig, start, len + 1, key, acc)
    end
  end

  defp scan_str_obj(<<?", rest::binary>>, orig, start, len, key, acc),
    do: finish_obj_val(rest, orig, start + len + 1, [{key, binary_part(orig, start, len)} | acc])

  defp scan_str_obj(<<?\\, rest::binary>>, orig, start, len, key, acc) do
    {val, after_val, next_pos} =
      parse_escape_bin(rest, orig, start + len + 1, binary_part(orig, start, len))

    parse_obj_rest(after_val, orig, next_pos, [{key, val} | acc])
  end

  defp scan_str_obj(<<>>, _orig, _start, _len, _key, _acc), do: throw(:unexpected_end_of_buffer)
  defp scan_str_obj(other, _orig, _start, _len, _key, _acc), do: throw({:unexpected_token, other})

  defp finish_obj_val(<<?,, ?", rest::binary>>, orig, pos, acc),
    do: scan_str_key(rest, orig, pos + 2, 0, acc)

  defp finish_obj_val(<<?}, rest::binary>>, _orig, pos, acc),
    do: {:maps.from_list(:lists.reverse(acc)), rest, pos + 1}

  defp finish_obj_val(rest, orig, pos, acc),
    do: parse_obj_rest(rest, orig, pos, acc)

  defp scan_str_obj_swar(<<w::56, rest::binary>> = bin, orig, start, len, key, acc) do
    if swar_safe7?(w) do
      scan_str_obj_swar(rest, orig, start, len + 7, key, acc)
    else
      scan_str_obj_tail(bin, orig, start, len, key, acc)
    end
  end

  defp scan_str_obj_swar(bin, orig, start, len, key, acc),
    do: scan_str_obj_tail(bin, orig, start, len, key, acc)

  defp scan_str_obj_tail(<<c, rest::binary>>, orig, start, len, key, acc)
       when c >= 0x20 and c != ?" and c != ?\\,
       do: scan_str_obj_tail(rest, orig, start, len + 1, key, acc)

  defp scan_str_obj_tail(<<?", rest::binary>>, orig, start, len, key, acc),
    do: finish_obj_val(rest, orig, start + len + 1, [{key, binary_part(orig, start, len)} | acc])

  defp scan_str_obj_tail(<<?\\, rest::binary>>, orig, start, len, key, acc) do
    {val, after_val, next_pos} =
      parse_escape_bin(rest, orig, start + len + 1, binary_part(orig, start, len))

    parse_obj_rest(after_val, orig, next_pos, [{key, val} | acc])
  end

  defp scan_str_obj_tail(<<>>, _orig, _start, _len, _key, _acc),
    do: throw(:unexpected_end_of_buffer)

  defp scan_str_obj_tail(other, _orig, _start, _len, _key, _acc),
    do: throw({:unexpected_token, other})

  defp scan_str_arr(<<c, rest::binary>>, orig, start, len, acc)
       when c >= 0x20 and c != ?" and c != ?\\ do
    if len == 7 do
      scan_str_arr_swar(rest, orig, start, 8, acc)
    else
      scan_str_arr(rest, orig, start, len + 1, acc)
    end
  end

  defp scan_str_arr(<<?", rest::binary>>, orig, start, len, acc),
    do: finish_arr_val(rest, orig, start + len + 1, [binary_part(orig, start, len) | acc])

  defp scan_str_arr(<<?\\, rest::binary>>, orig, start, len, acc) do
    {val, after_val, next_pos} =
      parse_escape_bin(rest, orig, start + len + 1, binary_part(orig, start, len))

    parse_arr_rest(after_val, orig, next_pos, [val | acc])
  end

  defp scan_str_arr(<<>>, _orig, _start, _len, _acc), do: throw(:unexpected_end_of_buffer)
  defp scan_str_arr(other, _orig, _start, _len, _acc), do: throw({:unexpected_token, other})

  defp finish_arr_val(<<?,, ?", rest::binary>>, orig, pos, acc),
    do: scan_str_arr(rest, orig, pos + 2, 0, acc)

  defp finish_arr_val(<<?], rest::binary>>, _orig, pos, acc),
    do: {:lists.reverse(acc), rest, pos + 1}

  defp finish_arr_val(rest, orig, pos, acc),
    do: parse_arr_rest(rest, orig, pos, acc)

  defp scan_str_arr_swar(<<w::56, rest::binary>> = bin, orig, start, len, acc) do
    if swar_safe7?(w) do
      scan_str_arr_swar(rest, orig, start, len + 7, acc)
    else
      scan_str_arr_tail(bin, orig, start, len, acc)
    end
  end

  defp scan_str_arr_swar(bin, orig, start, len, acc),
    do: scan_str_arr_tail(bin, orig, start, len, acc)

  defp scan_str_arr_tail(<<c, rest::binary>>, orig, start, len, acc)
       when c >= 0x20 and c != ?" and c != ?\\,
       do: scan_str_arr_tail(rest, orig, start, len + 1, acc)

  defp scan_str_arr_tail(<<?", rest::binary>>, orig, start, len, acc),
    do: finish_arr_val(rest, orig, start + len + 1, [binary_part(orig, start, len) | acc])

  defp scan_str_arr_tail(<<?\\, rest::binary>>, orig, start, len, acc) do
    {val, after_val, next_pos} =
      parse_escape_bin(rest, orig, start + len + 1, binary_part(orig, start, len))

    parse_arr_rest(after_val, orig, next_pos, [val | acc])
  end

  defp scan_str_arr_tail(<<>>, _orig, _start, _len, _acc), do: throw(:unexpected_end_of_buffer)
  defp scan_str_arr_tail(other, _orig, _start, _len, _acc), do: throw({:unexpected_token, other})

  defp scan_str_ret_swar(<<w::56, rest::binary>> = bin, orig, start, len) do
    if swar_safe7?(w) do
      scan_str_ret_swar(rest, orig, start, len + 7)
    else
      scan_str_ret_tail(bin, orig, start, len)
    end
  end

  defp scan_str_ret_swar(bin, orig, start, len), do: scan_str_ret_tail(bin, orig, start, len)

  defp scan_str_ret_tail(<<c, rest::binary>>, orig, start, len)
       when c >= 0x20 and c != ?" and c != ?\\,
       do: scan_str_ret_tail(rest, orig, start, len + 1)

  defp scan_str_ret_tail(<<?", rest::binary>>, orig, start, len),
    do: {binary_part(orig, start, len), rest, start + len + 1}

  defp scan_str_ret_tail(<<?\\, rest::binary>>, orig, start, len),
    do: parse_escape_bin(rest, orig, start + len + 1, binary_part(orig, start, len))

  defp scan_str_ret_tail(<<>>, _orig, _start, _len), do: throw(:unexpected_end_of_buffer)
  defp scan_str_ret_tail(other, _orig, _start, _len), do: throw({:unexpected_token, other})

  @compile {:inline, swar_safe7?: 1}
  defp swar_safe7?(w) do
    q = bxor(w, @quot7)
    s = bxor(w, @bslh7)

    (((w - @ctrl7 &&& bnot(w)) |||
        (q - @ones7 &&& bnot(q)) |||
        (s - @ones7 &&& bnot(s))) &&& @high7) == 0
  end

  # Escaped strings: single appendable binary accumulator.
  defp parse_escape_bin(<<?", rest::binary>>, orig, pos, acc),
    do: scan_esc_cont(rest, orig, pos + 1, 0, <<acc::binary, ?">>)

  defp parse_escape_bin(<<?\\, rest::binary>>, orig, pos, acc),
    do: scan_esc_cont(rest, orig, pos + 1, 0, <<acc::binary, ?\\>>)

  defp parse_escape_bin(<<?/, rest::binary>>, orig, pos, acc),
    do: scan_esc_cont(rest, orig, pos + 1, 0, <<acc::binary, ?/>>)

  defp parse_escape_bin(<<?b, rest::binary>>, orig, pos, acc),
    do: scan_esc_cont(rest, orig, pos + 1, 0, <<acc::binary, ?\b>>)

  defp parse_escape_bin(<<?f, rest::binary>>, orig, pos, acc),
    do: scan_esc_cont(rest, orig, pos + 1, 0, <<acc::binary, ?\f>>)

  defp parse_escape_bin(<<?n, rest::binary>>, orig, pos, acc),
    do: scan_esc_cont(rest, orig, pos + 1, 0, <<acc::binary, ?\n>>)

  defp parse_escape_bin(<<?r, rest::binary>>, orig, pos, acc),
    do: scan_esc_cont(rest, orig, pos + 1, 0, <<acc::binary, ?\r>>)

  defp parse_escape_bin(<<?t, rest::binary>>, orig, pos, acc),
    do: scan_esc_cont(rest, orig, pos + 1, 0, <<acc::binary, ?\t>>)

  defp parse_escape_bin(<<?u, a, b, c, d, rest::binary>>, orig, pos, acc) do
    code = decode_hex4(a, b, c, d, rest)

    cond do
      code >= 0xD800 and code <= 0xDBFF ->
        parse_low_surrogate(rest, orig, pos + 5, acc, code)

      code >= 0xDC00 and code <= 0xDFFF ->
        throw({:unexpected_token, <<a, b, c, d, rest::binary>>})

      true ->
        scan_esc_cont(rest, orig, pos + 5, 0, <<acc::binary, code::utf8>>)
    end
  end

  defp parse_escape_bin(<<?u, rest::binary>>, _orig, _pos, _acc) do
    throw_truncated_hex(rest)
  end

  defp parse_escape_bin(<<>>, _orig, _pos, _acc), do: throw(:unexpected_end_of_buffer)

  defp parse_escape_bin(rest, _orig, _pos, _acc),
    do: throw({:unexpected_token, <<?\\, rest::binary>>})

  defp parse_low_surrogate(<<?\\, ?u, e, f, g, h, rest::binary>>, orig, pos, acc, high) do
    low = decode_hex4(e, f, g, h, rest)

    if low >= 0xDC00 and low <= 0xDFFF do
      cp_val = 0x10000 + ((high &&& 0x3FF) <<< 10) + (low &&& 0x3FF)
      scan_esc_cont(rest, orig, pos + 6, 0, <<acc::binary, cp_val::utf8>>)
    else
      throw({:unexpected_token, <<?\\, ?u, e, f, g, h, rest::binary>>})
    end
  end

  defp parse_low_surrogate(<<?\\, ?u, rest::binary>>, _orig, _pos, _acc, _high),
    do: throw_truncated_hex(rest)

  defp parse_low_surrogate(<<>>, _orig, _pos, _acc, _high), do: throw(:unexpected_end_of_buffer)

  defp parse_low_surrogate(<<?\\>>, _orig, _pos, _acc, _high),
    do: throw(:unexpected_end_of_buffer)

  defp parse_low_surrogate(rest, _orig, _pos, _acc, _high), do: throw({:unexpected_token, rest})

  defp scan_esc_cont(<<?\\, rest::binary>>, orig, pos, 0, acc),
    do: parse_escape_bin(rest, orig, pos + 1, acc)

  defp scan_esc_cont(<<?", rest::binary>>, _orig, pos, 0, acc),
    do: {acc, rest, pos + 1}

  defp scan_esc_cont(<<w::56, rest::binary>> = bin, orig, start, len, acc) do
    if swar_safe7?(w) do
      scan_esc_cont(rest, orig, start, len + 7, acc)
    else
      scan_esc_tail(bin, orig, start, len, acc)
    end
  end

  defp scan_esc_cont(bin, orig, start, len, acc), do: scan_esc_tail(bin, orig, start, len, acc)

  defp scan_esc_tail(<<c, rest::binary>>, orig, start, len, acc)
       when c >= 0x20 and c != ?" and c != ?\\,
       do: scan_esc_tail(rest, orig, start, len + 1, acc)

  defp scan_esc_tail(<<?", rest::binary>>, orig, start, len, acc),
    do: {<<acc::binary, binary_part(orig, start, len)::binary>>, rest, start + len + 1}

  defp scan_esc_tail(<<?\\, rest::binary>>, orig, start, len, acc) do
    next_acc = <<acc::binary, binary_part(orig, start, len)::binary>>
    parse_escape_bin(rest, orig, start + len + 1, next_acc)
  end

  defp scan_esc_tail(<<>>, _orig, _start, _len, _acc), do: throw(:unexpected_end_of_buffer)
  defp scan_esc_tail(other, _orig, _start, _len, _acc), do: throw({:unexpected_token, other})

  defp decode_hex4(a, b, c, d, rest) do
    v1 = hex_nibble(a)
    if v1 < 0, do: throw({:unexpected_token, <<a, b, c, d, rest::binary>>})
    v2 = hex_nibble(b)
    if v2 < 0, do: throw({:unexpected_token, <<b, c, d, rest::binary>>})
    v3 = hex_nibble(c)
    if v3 < 0, do: throw({:unexpected_token, <<c, d, rest::binary>>})
    v4 = hex_nibble(d)
    if v4 < 0, do: throw({:unexpected_token, <<d, rest::binary>>})
    v1 <<< 12 ||| v2 <<< 8 ||| v3 <<< 4 ||| v4
  end

  @compile {:inline, hex_nibble: 1}
  defp hex_nibble(c) when c in ?0..?9, do: c - ?0
  defp hex_nibble(c) when c in ?a..?f, do: c - ?a + 10
  defp hex_nibble(c) when c in ?A..?F, do: c - ?A + 10
  defp hex_nibble(_c), do: -1

  defp throw_truncated_hex(<<>>), do: throw(:unexpected_end_of_buffer)

  defp throw_truncated_hex(<<c, rest::binary>> = bin) do
    if hex_nibble(c) < 0, do: throw({:unexpected_token, bin}), else: throw_truncated_hex(rest)
  end

  # Numbers
  defp parse_pos_digit(?0, rest, orig, pos), do: parse_zero_ret(rest, orig, pos, 1)
  defp parse_pos_digit(d, rest, orig, pos), do: parse_pos_int_ret(rest, d - ?0, orig, pos, 1)

  defp parse_neg_digit(?0, rest, orig, pos), do: parse_zero_ret(rest, orig, pos, 2)
  defp parse_neg_digit(d, rest, orig, pos), do: parse_neg_int_ret(rest, d - ?0, orig, pos, 2)

  defp parse_pos_int_obj(<<d, rest::binary>>, acc, orig, start, len, key, obj_acc)
       when d in ?0..?9,
       do: parse_pos_int_obj(rest, acc * 10 + (d - ?0), orig, start, len + 1, key, obj_acc)

  defp parse_pos_int_obj(<<?., d, rest::binary>>, _acc, orig, start, len, key, obj_acc)
       when d in ?0..?9,
       do: parse_frac_obj(rest, orig, start, len + 2, key, obj_acc)

  defp parse_pos_int_obj(<<e, rest::binary>>, _acc, orig, start, len, key, obj_acc)
       when e in [?e, ?E] do
    {val, after_val, next_pos} = parse_int_exp(rest, orig, start, len, e)
    parse_obj_rest(after_val, orig, next_pos, [{key, val} | obj_acc])
  end

  defp parse_pos_int_obj(rest, acc, orig, start, len, key, obj_acc),
    do: finish_obj_val(rest, orig, start + len, [{key, acc} | obj_acc])

  defp parse_frac_obj(<<d, rest::binary>>, orig, start, len, key, obj_acc) when d in ?0..?9,
    do: parse_frac_obj(rest, orig, start, len + 1, key, obj_acc)

  defp parse_frac_obj(<<e, rest::binary>>, orig, start, len, key, obj_acc) when e in [?e, ?E] do
    {val, after_val, next_pos} = parse_exp_sign(rest, orig, start, len + 1)
    parse_obj_rest(after_val, orig, next_pos, [{key, val} | obj_acc])
  end

  defp parse_frac_obj(rest, orig, start, len, key, obj_acc) do
    val = parse_float!(binary_part(orig, start, len))
    finish_obj_val(rest, orig, start + len, [{key, val} | obj_acc])
  end

  defp parse_pos_int_arr(<<d, rest::binary>>, acc, orig, start, len, arr_acc) when d in ?0..?9,
    do: parse_pos_int_arr(rest, acc * 10 + (d - ?0), orig, start, len + 1, arr_acc)

  defp parse_pos_int_arr(<<?., d, rest::binary>>, _acc, orig, start, len, arr_acc)
       when d in ?0..?9,
       do: parse_frac_arr(rest, orig, start, len + 2, arr_acc)

  defp parse_pos_int_arr(<<e, rest::binary>>, _acc, orig, start, len, arr_acc)
       when e in [?e, ?E] do
    {val, after_val, next_pos} = parse_int_exp(rest, orig, start, len, e)
    parse_arr_rest(after_val, orig, next_pos, [val | arr_acc])
  end

  defp parse_pos_int_arr(rest, acc, orig, start, len, arr_acc),
    do: finish_arr_val(rest, orig, start + len, [acc | arr_acc])

  defp parse_frac_arr(<<d, rest::binary>>, orig, start, len, arr_acc) when d in ?0..?9,
    do: parse_frac_arr(rest, orig, start, len + 1, arr_acc)

  defp parse_frac_arr(<<e, rest::binary>>, orig, start, len, arr_acc) when e in [?e, ?E] do
    {val, after_val, next_pos} = parse_exp_sign(rest, orig, start, len + 1)
    parse_arr_rest(after_val, orig, next_pos, [val | arr_acc])
  end

  defp parse_frac_arr(rest, orig, start, len, arr_acc) do
    val = parse_float!(binary_part(orig, start, len))
    finish_arr_val(rest, orig, start + len, [val | arr_acc])
  end

  defp parse_zero_ret(<<?., d, rest::binary>>, orig, start, len) when d in ?0..?9,
    do: parse_frac_ret(rest, orig, start, len + 2)

  defp parse_zero_ret(<<e, rest::binary>>, orig, start, len) when e in [?e, ?E],
    do: parse_int_exp(rest, orig, start, len, e)

  defp parse_zero_ret(rest, _orig, start, len), do: {0, rest, start + len}

  defp parse_pos_int_ret(<<d, rest::binary>>, acc, orig, start, len) when d in ?0..?9,
    do: parse_pos_int_ret(rest, acc * 10 + (d - ?0), orig, start, len + 1)

  defp parse_pos_int_ret(<<?., d, rest::binary>>, _acc, orig, start, len) when d in ?0..?9,
    do: parse_frac_ret(rest, orig, start, len + 2)

  defp parse_pos_int_ret(<<e, rest::binary>>, _acc, orig, start, len) when e in [?e, ?E],
    do: parse_int_exp(rest, orig, start, len, e)

  defp parse_pos_int_ret(rest, acc, _orig, start, len), do: {acc, rest, start + len}

  defp parse_neg_int_ret(<<d, rest::binary>>, acc, orig, start, len) when d in ?0..?9,
    do: parse_neg_int_ret(rest, acc * 10 + (d - ?0), orig, start, len + 1)

  defp parse_neg_int_ret(<<?., d, rest::binary>>, _acc, orig, start, len) when d in ?0..?9,
    do: parse_frac_ret(rest, orig, start, len + 2)

  defp parse_neg_int_ret(<<e, rest::binary>>, _acc, orig, start, len) when e in [?e, ?E],
    do: parse_int_exp(rest, orig, start, len, e)

  defp parse_neg_int_ret(rest, acc, _orig, start, len), do: {-acc, rest, start + len}

  defp parse_frac_ret(<<d, rest::binary>>, orig, start, len) when d in ?0..?9,
    do: parse_frac_ret(rest, orig, start, len + 1)

  defp parse_frac_ret(<<e, rest::binary>>, orig, start, len) when e in [?e, ?E],
    do: parse_exp_sign(rest, orig, start, len + 1)

  defp parse_frac_ret(rest, orig, start, len),
    do: {parse_float!(binary_part(orig, start, len)), rest, start + len}

  defp parse_exp_sign(<<s, d, rest::binary>>, orig, start, len)
       when s in [?+, ?-] and d in ?0..?9,
       do: parse_exp_digits(rest, orig, start, len + 2)

  defp parse_exp_sign(<<d, rest::binary>>, orig, start, len) when d in ?0..?9,
    do: parse_exp_digits(rest, orig, start, len + 1)

  defp parse_exp_sign(<<>>, _orig, _start, _len), do: throw(:unexpected_end_of_buffer)

  defp parse_exp_sign(<<s>>, _orig, _start, _len) when s in [?+, ?-],
    do: throw(:unexpected_end_of_buffer)

  defp parse_exp_sign(other, _orig, _start, _len), do: throw({:unexpected_token, other})

  defp parse_exp_digits(<<d, rest::binary>>, orig, start, len) when d in ?0..?9,
    do: parse_exp_digits(rest, orig, start, len + 1)

  defp parse_exp_digits(rest, orig, start, len),
    do: {parse_float!(binary_part(orig, start, len)), rest, start + len}

  defp parse_int_exp(<<s, d, rest::binary>>, orig, start, int_len, e)
       when s in [?+, ?-] and d in ?0..?9,
       do: parse_int_exp_digits(rest, orig, start, int_len, 2, e)

  defp parse_int_exp(<<d, rest::binary>>, orig, start, int_len, e) when d in ?0..?9,
    do: parse_int_exp_digits(rest, orig, start, int_len, 1, e)

  defp parse_int_exp(<<>>, _orig, _start, _int_len, _e), do: throw(:unexpected_end_of_buffer)

  defp parse_int_exp(<<s>>, _orig, _start, _int_len, _e) when s in [?+, ?-],
    do: throw(:unexpected_end_of_buffer)

  defp parse_int_exp(other, _orig, _start, _int_len, _e), do: throw({:unexpected_token, other})

  defp parse_int_exp_digits(<<d, rest::binary>>, orig, start, int_len, exp_len, e)
       when d in ?0..?9,
       do: parse_int_exp_digits(rest, orig, start, int_len, exp_len + 1, e)

  defp parse_int_exp_digits(rest, orig, start, int_len, exp_len, e) do
    int_part = binary_part(orig, start, int_len)
    exp_part = binary_part(orig, start + int_len + 1, exp_len)
    total_len = int_len + 1 + exp_len
    raw_token = binary_part(orig, start, total_len)
    val = parse_float!(<<int_part::binary, ?., ?0, e, exp_part::binary>>, raw_token)
    {val, rest, start + total_len}
  end

  defp parse_float!(num_bin) do
    :erlang.binary_to_float(num_bin)
  rescue
    ArgumentError -> throw({:unexpected_token, num_bin})
  end

  defp parse_float!(num_bin, raw_token) do
    :erlang.binary_to_float(num_bin)
  rescue
    ArgumentError -> throw({:unexpected_token, raw_token})
  end
end
