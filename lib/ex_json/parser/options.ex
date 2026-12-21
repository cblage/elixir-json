defmodule ExJSON.Parser.Options do
  @moduledoc false

  alias ExJSON.Decoder.UnexpectedEndOfBufferError
  alias ExJSON.Decoder.UnexpectedTokenError
  alias ExJSON.OrderedObject
  alias ExJSON.Parser
  alias ExJSON.Parser.Number, as: NumberParser

  @type config ::
          {(binary() -> term()), boolean(), :maps | :ordered_objects, :native | :decimals}

  @spec parse_opts!(keyword()) :: :default | config()
  def parse_opts!(opts) when is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "expected keyword list of decode options, got: #{inspect(opts)}"
    end

    parse_opts_loop(opts, :strings, :reference, :maps, :native)
  end

  def parse_opts!(opts) do
    raise ArgumentError, "expected keyword list of decode options, got: #{inspect(opts)}"
  end

  @spec decode(binary() | list() | bitstring(), config()) :: {:ok, term()} | {:error, term()}
  def decode(bin, cfg) when is_binary(bin) do
    {val, rest} = parse_value(skip_ws(bin), [], cfg)
    finish_decode(skip_ws(rest), val)
  catch
    :throw, reason -> {:error, reason}
  end

  def decode(charlist, cfg) when is_list(charlist) do
    case charlist_to_binary(charlist) do
      {:ok, binary} ->
        binary |> decode(cfg) |> format_charlist_result()

      :error ->
        {:error, {:unexpected_token, charlist}}
    end
  end

  def decode(bitstring, _cfg), do: {:error, {:unexpected_token, bitstring}}

  @spec decode!(binary() | list() | bitstring(), config()) :: term()
  def decode!(bin, cfg) when is_binary(bin) do
    case decode(bin, cfg) do
      {:ok, value} ->
        value

      {:error, :unexpected_end_of_buffer} ->
        raise UnexpectedEndOfBufferError, position: byte_size(bin)

      {:error, {:unexpected_token, tok}} ->
        raise UnexpectedTokenError,
          token: tok,
          position: UnexpectedTokenError.token_position(bin, tok)
    end
  end

  def decode!(charlist, cfg) when is_list(charlist) do
    case charlist_to_binary(charlist) do
      {:ok, binary} ->
        decode_charlist!(binary, cfg)

      :error ->
        raise UnexpectedTokenError, token: charlist
    end
  end

  def decode!(bitstring, _cfg) do
    raise UnexpectedTokenError, token: bitstring
  end

  defp decode_charlist!(binary, cfg) do
    case decode(binary, cfg) do
      {:ok, value} ->
        value

      {:error, :unexpected_end_of_buffer} ->
        raise UnexpectedEndOfBufferError, position: byte_size(binary)

      {:error, {:unexpected_token, tok}} ->
        pos = UnexpectedTokenError.token_position(binary, tok)
        tok_out = if is_binary(tok), do: to_charlist(tok), else: tok
        raise UnexpectedTokenError, token: tok_out, position: pos
    end
  end

  defp parse_opts_loop([{:keys, mode} | rest], _keys, strings, objects, floats)
       when mode in [:strings, :atoms, :atoms!] or is_function(mode, 1) do
    parse_opts_loop(rest, mode, strings, objects, floats)
  end

  defp parse_opts_loop([{:keys, other} | _], _keys, _strings, _objects, _floats) do
    raise ArgumentError,
          "invalid :keys option: #{inspect(other)} " <>
            "(expected :strings, :atoms, :atoms!, or a 1-arity function)"
  end

  defp parse_opts_loop([{:strings, mode} | rest], keys, _strings, objects, floats)
       when mode in [:reference, :copy] do
    parse_opts_loop(rest, keys, mode, objects, floats)
  end

  defp parse_opts_loop([{:strings, other} | _], _keys, _strings, _objects, _floats) do
    raise ArgumentError,
          "invalid :strings option: #{inspect(other)} (expected :reference or :copy)"
  end

  defp parse_opts_loop([{:objects, mode} | rest], keys, strings, _objects, floats)
       when mode in [:maps, :ordered_objects] do
    parse_opts_loop(rest, keys, strings, mode, floats)
  end

  defp parse_opts_loop([{:objects, other} | _], _keys, _strings, _objects, _floats) do
    raise ArgumentError,
          "invalid :objects option: #{inspect(other)} (expected :maps or :ordered_objects)"
  end

  defp parse_opts_loop([{:floats, :native} | rest], keys, strings, objects, _floats) do
    parse_opts_loop(rest, keys, strings, objects, :native)
  end

  defp parse_opts_loop([{:floats, :decimals} | rest], keys, strings, objects, _floats) do
    ensure_decimal_available!()
    parse_opts_loop(rest, keys, strings, objects, :decimals)
  end

  defp parse_opts_loop([{:floats, other} | _], _keys, _strings, _objects, _floats) do
    raise ArgumentError,
          "invalid :floats option: #{inspect(other)} (expected :native or :decimals)"
  end

  defp parse_opts_loop([{key, _} | _], _keys, _strings, _objects, _floats) do
    raise ArgumentError, "unknown decode option: #{inspect(key)}"
  end

  defp parse_opts_loop([], :strings, :reference, :maps, :native), do: :default

  defp parse_opts_loop([], keys, strings, objects, floats) do
    copy? = strings == :copy
    {build_key_fn(keys, copy?), copy?, objects, floats}
  end

  if Code.ensure_loaded?(Decimal) do
    defp ensure_decimal_available!, do: :ok
  else
    defp ensure_decimal_available! do
      raise ArgumentError, "decimal library not found, :decimals option not available"
    end
  end

  defp build_key_fn(:strings, false), do: & &1
  defp build_key_fn(:strings, true), do: &:binary.copy/1
  defp build_key_fn(:atoms, _copy?), do: &String.to_atom/1
  defp build_key_fn(:atoms!, _copy?), do: &String.to_existing_atom/1
  defp build_key_fn(fun, false), do: fun
  defp build_key_fn(fun, true), do: fn key -> fun.(:binary.copy(key)) end

  defp finish_decode(<<>>, val), do: {:ok, val}
  defp finish_decode(other, _val), do: {:error, {:unexpected_token, other}}

  defp parse_value(<<?{, rest::binary>>, stk, cfg), do: parse_obj_start(skip_ws(rest), stk, cfg)
  defp parse_value(<<?[, rest::binary>>, stk, cfg), do: parse_arr_start(skip_ws(rest), stk, cfg)

  defp parse_value(<<?", _::binary>> = bin, stk, {_key_fn, copy?, _objs, _floats} = cfg) do
    {str, rest} = parse_string!(bin)
    val = if copy?, do: :binary.copy(str), else: str
    ret_val(rest, val, stk, cfg)
  end

  defp parse_value(<<?t, ?r, ?u, ?e, rest::binary>>, stk, cfg), do: ret_val(rest, true, stk, cfg)

  defp parse_value(<<?f, ?a, ?l, ?s, ?e, rest::binary>>, stk, cfg),
    do: ret_val(rest, false, stk, cfg)

  defp parse_value(<<?n, ?u, ?l, ?l, rest::binary>>, stk, cfg), do: ret_val(rest, nil, stk, cfg)

  defp parse_value(<<?-, ?0, rest::binary>> = bin, stk, {_k, _c, _o, :native} = cfg) do
    {val, after_num, _pos} = NumberParser.parse_neg_zero(rest, bin, 0)
    ret_val(after_num, val, stk, cfg)
  end

  defp parse_value(<<?-, d, rest::binary>> = bin, stk, {_k, _c, _o, :native} = cfg)
       when d in ?1..?9 do
    {val, after_num, _pos} = NumberParser.parse_neg_int(rest, d - ?0, bin, 0, 2)
    ret_val(after_num, val, stk, cfg)
  end

  defp parse_value(<<?0, rest::binary>> = bin, stk, {_k, _c, _o, :native} = cfg) do
    {val, after_num, _pos} = NumberParser.parse_zero(rest, bin, 0)
    ret_val(after_num, val, stk, cfg)
  end

  defp parse_value(<<d, rest::binary>> = bin, stk, {_k, _c, _o, :native} = cfg)
       when d in ?1..?9 do
    {val, after_num, _pos} = NumberParser.parse_pos_int(rest, d - ?0, bin, 0, 1)
    ret_val(after_num, val, stk, cfg)
  end

  defp parse_value(<<?-, ?0, rest::binary>> = bin, stk, {_k, _c, _o, :decimals} = cfg) do
    {val, after_num} = parse_dec_zero(rest, bin, 2)
    ret_val(after_num, val, stk, cfg)
  end

  defp parse_value(<<?-, d, rest::binary>> = bin, stk, {_k, _c, _o, :decimals} = cfg)
       when d in ?1..?9 do
    {val, after_num} = parse_dec_int(rest, bin, 2)
    ret_val(after_num, val, stk, cfg)
  end

  defp parse_value(<<?0, rest::binary>> = bin, stk, {_k, _c, _o, :decimals} = cfg) do
    {val, after_num} = parse_dec_zero(rest, bin, 1)
    ret_val(after_num, val, stk, cfg)
  end

  defp parse_value(<<d, rest::binary>> = bin, stk, {_k, _c, _o, :decimals} = cfg)
       when d in ?1..?9 do
    {val, after_num} = parse_dec_int(rest, bin, 1)
    ret_val(after_num, val, stk, cfg)
  end

  defp parse_value(<<>>, _stk, _cfg), do: throw(:unexpected_end_of_buffer)
  defp parse_value(other, _stk, _cfg), do: throw({:unexpected_token, other})

  defp parse_dec_zero(<<?., d, rest::binary>>, orig, len) when d in ?0..?9,
    do: parse_dec_frac(rest, orig, len + 2)

  defp parse_dec_zero(<<e, rest::binary>>, orig, len) when e in [?e, ?E],
    do: parse_dec_exp_sign(rest, orig, len + 1)

  defp parse_dec_zero(rest, _orig, _len), do: {0, rest}

  defp parse_dec_int(<<d, rest::binary>>, orig, len) when d in ?0..?9,
    do: parse_dec_int(rest, orig, len + 1)

  defp parse_dec_int(<<?., d, rest::binary>>, orig, len) when d in ?0..?9,
    do: parse_dec_frac(rest, orig, len + 2)

  defp parse_dec_int(<<e, rest::binary>>, orig, len) when e in [?e, ?E],
    do: parse_dec_exp_sign(rest, orig, len + 1)

  defp parse_dec_int(rest, orig, len),
    do: {:erlang.binary_to_integer(binary_part(orig, 0, len)), rest}

  defp parse_dec_frac(<<d, rest::binary>>, orig, len) when d in ?0..?9,
    do: parse_dec_frac(rest, orig, len + 1)

  defp parse_dec_frac(<<e, rest::binary>>, orig, len) when e in [?e, ?E],
    do: parse_dec_exp_sign(rest, orig, len + 1)

  defp parse_dec_frac(rest, orig, len), do: {parse_decimal!(binary_part(orig, 0, len)), rest}

  defp parse_dec_exp_sign(<<s, d, rest::binary>>, orig, len)
       when s in [?+, ?-] and d in ?0..?9,
       do: parse_dec_exp_digits(rest, orig, len + 2)

  defp parse_dec_exp_sign(<<d, rest::binary>>, orig, len) when d in ?0..?9,
    do: parse_dec_exp_digits(rest, orig, len + 1)

  defp parse_dec_exp_sign(<<>>, _orig, _len), do: throw(:unexpected_end_of_buffer)

  defp parse_dec_exp_sign(<<s>>, _orig, _len) when s in [?+, ?-],
    do: throw(:unexpected_end_of_buffer)

  defp parse_dec_exp_sign(other, _orig, _len), do: throw({:unexpected_token, other})

  defp parse_dec_exp_digits(<<d, rest::binary>>, orig, len) when d in ?0..?9,
    do: parse_dec_exp_digits(rest, orig, len + 1)

  defp parse_dec_exp_digits(rest, orig, len),
    do: {parse_decimal!(binary_part(orig, 0, len)), rest}

  if Code.ensure_loaded?(Decimal) do
    defp parse_decimal!(num_bin) do
      Decimal.new(num_bin)
    rescue
      Decimal.Error -> throw({:unexpected_token, num_bin})
    end
  else
    defp parse_decimal!(num_bin), do: throw({:unexpected_token, num_bin})
  end

  defp parse_obj_start(<<?}, rest::binary>>, stk, {_k, _c, :maps, _f} = cfg),
    do: ret_val(rest, %{}, stk, cfg)

  defp parse_obj_start(<<?}, rest::binary>>, stk, {_k, _c, :ordered_objects, _f} = cfg),
    do: ret_val(rest, OrderedObject.new([]), stk, cfg)

  defp parse_obj_start(bin, stk, cfg), do: parse_obj_key(bin, [], stk, cfg)

  defp parse_obj_key(<<?", _::binary>> = bin, acc, stk, {key_fn, _c, _o, _f} = cfg) do
    {raw_key, rest} = parse_string!(bin)
    key = key_fn.(raw_key)
    parse_colon(skip_ws(rest), key, acc, stk, cfg)
  end

  defp parse_obj_key(<<>>, _acc, _stk, _cfg), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_key(other, _acc, _stk, _cfg), do: throw({:unexpected_token, other})

  defp parse_colon(<<?:, rest::binary>>, key, acc, stk, cfg) do
    parse_value(skip_ws(rest), [:obj, key, acc | stk], cfg)
  end

  defp parse_colon(<<>>, _key, _acc, _stk, _cfg), do: throw(:unexpected_end_of_buffer)
  defp parse_colon(other, _key, _acc, _stk, _cfg), do: throw({:unexpected_token, other})

  defp parse_obj_rest(<<?,, rest::binary>>, acc, stk, cfg) do
    parse_obj_key(skip_ws(rest), acc, stk, cfg)
  end

  defp parse_obj_rest(<<?}, rest::binary>>, acc, stk, {_k, _c, :maps, _f} = cfg) do
    ret_val(rest, :maps.from_list(:lists.reverse(acc)), stk, cfg)
  end

  defp parse_obj_rest(<<?}, rest::binary>>, acc, stk, {_k, _c, :ordered_objects, _f} = cfg) do
    ret_val(rest, OrderedObject.new(:lists.reverse(acc)), stk, cfg)
  end

  defp parse_obj_rest(<<>>, _acc, _stk, _cfg), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_rest(other, _acc, _stk, _cfg), do: throw({:unexpected_token, other})

  defp parse_arr_start(<<?], rest::binary>>, stk, cfg), do: ret_val(rest, [], stk, cfg)
  defp parse_arr_start(bin, stk, cfg), do: parse_value(bin, [:arr, [] | stk], cfg)

  defp parse_arr_rest(<<?,, rest::binary>>, acc, stk, cfg) do
    parse_value(skip_ws(rest), [:arr, acc | stk], cfg)
  end

  defp parse_arr_rest(<<?], rest::binary>>, acc, stk, cfg) do
    ret_val(rest, :lists.reverse(acc), stk, cfg)
  end

  defp parse_arr_rest(<<>>, _acc, _stk, _cfg), do: throw(:unexpected_end_of_buffer)
  defp parse_arr_rest(other, _acc, _stk, _cfg), do: throw({:unexpected_token, other})

  defp ret_val(rest, val, [], _cfg), do: {val, rest}

  defp ret_val(rest, val, [:obj, key, acc | stk], cfg) do
    parse_obj_rest(skip_ws(rest), [{key, val} | acc], stk, cfg)
  end

  defp ret_val(rest, val, [:arr, acc | stk], cfg) do
    parse_arr_rest(skip_ws(rest), [val | acc], stk, cfg)
  end

  defp parse_string!(bin) do
    case Parser.parse_string(bin) do
      {:ok, str, rest} -> {str, rest}
      {:error, reason} -> throw(reason)
    end
  end

  defp skip_ws(<<ws, rest::binary>>) when ws in [?\s, ?\n, ?\r, ?\t], do: skip_ws(rest)
  defp skip_ws(rest), do: rest

  defp format_charlist_result({:error, {:unexpected_token, bin}}) when is_binary(bin) do
    {:error, {:unexpected_token, to_charlist(bin)}}
  end

  defp format_charlist_result(other), do: other

  defp charlist_to_binary(charlist) do
    case :unicode.characters_to_binary(charlist) do
      bin when is_binary(bin) -> {:ok, bin}
      _ -> :error
    end
  rescue
    ArgumentError -> :error
  end
end
