defmodule ExJSON.Parser.Options do
  @moduledoc false

  alias ExJSON.Parser
  alias ExJSON.Parser.Number, as: NumberParser

  @spec parse_opts!(keyword()) :: :default | {(binary() -> term()), boolean()}
  def parse_opts!(opts) when is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "expected keyword list of decode options, got: #{inspect(opts)}"
    end

    parse_opts_loop(opts, :strings, :reference)
  end

  def parse_opts!(opts) do
    raise ArgumentError, "expected keyword list of decode options, got: #{inspect(opts)}"
  end

  @spec decode(binary() | list() | bitstring(), {(binary() -> term()), boolean()}) ::
          {:ok, term()} | {:error, term()}
  def decode(bin, {key_fn, copy?}) when is_binary(bin) do
    {val, rest} = parse_value(skip_ws(bin), [], key_fn, copy?)
    finish_decode(skip_ws(rest), val)
  catch
    :throw, reason -> {:error, reason}
  end

  def decode(charlist, opts) when is_list(charlist) do
    case charlist_to_binary(charlist) do
      {:ok, binary} ->
        binary |> decode(opts) |> format_charlist_result()

      :error ->
        {:error, {:unexpected_token, charlist}}
    end
  end

  def decode(bitstring, _opts), do: {:error, {:unexpected_token, bitstring}}

  @spec decode!(binary() | list() | bitstring(), {(binary() -> term()), boolean()}) :: term()
  def decode!(input, opts) do
    case decode(input, opts) do
      {:ok, value} -> value
      {:error, :unexpected_end_of_buffer} -> raise ExJSON.Decoder.UnexpectedEndOfBufferError
      {:error, {:unexpected_token, tok}} -> raise ExJSON.Decoder.UnexpectedTokenError, token: tok
    end
  end

  defp parse_opts_loop([{:keys, mode} | rest], _keys, strings)
       when mode in [:strings, :atoms, :atoms!] or is_function(mode, 1) do
    parse_opts_loop(rest, mode, strings)
  end

  defp parse_opts_loop([{:keys, other} | _], _keys, _strings) do
    raise ArgumentError,
          "invalid :keys option: #{inspect(other)} " <>
            "(expected :strings, :atoms, :atoms!, or a 1-arity function)"
  end

  defp parse_opts_loop([{:strings, mode} | rest], keys, _strings)
       when mode in [:reference, :copy] do
    parse_opts_loop(rest, keys, mode)
  end

  defp parse_opts_loop([{:strings, other} | _], _keys, _strings) do
    raise ArgumentError,
          "invalid :strings option: #{inspect(other)} (expected :reference or :copy)"
  end

  defp parse_opts_loop([{key, _} | _], _keys, _strings) do
    raise ArgumentError, "unknown decode option: #{inspect(key)}"
  end

  defp parse_opts_loop([], :strings, :reference), do: :default

  defp parse_opts_loop([], keys, strings) do
    copy? = strings == :copy
    {build_key_fn(keys, copy?), copy?}
  end

  defp build_key_fn(:strings, true), do: &:binary.copy/1
  defp build_key_fn(:atoms, _copy?), do: &String.to_atom/1
  defp build_key_fn(:atoms!, _copy?), do: &String.to_existing_atom/1
  defp build_key_fn(fun, false), do: fun
  defp build_key_fn(fun, true), do: fn key -> fun.(:binary.copy(key)) end

  defp finish_decode(<<>>, val), do: {:ok, val}
  defp finish_decode(other, _val), do: {:error, {:unexpected_token, other}}

  defp parse_value(<<?{, rest::binary>>, stk, key_fn, copy?) do
    parse_obj_start(skip_ws(rest), stk, key_fn, copy?)
  end

  defp parse_value(<<?[, rest::binary>>, stk, key_fn, copy?) do
    parse_arr_start(skip_ws(rest), stk, key_fn, copy?)
  end

  defp parse_value(<<?", _::binary>> = bin, stk, key_fn, copy?) do
    {str, rest} = parse_string!(bin)
    val = if copy?, do: :binary.copy(str), else: str
    ret_val(rest, val, stk, key_fn, copy?)
  end

  defp parse_value(<<?t, ?r, ?u, ?e, rest::binary>>, stk, key_fn, copy?),
    do: ret_val(rest, true, stk, key_fn, copy?)

  defp parse_value(<<?f, ?a, ?l, ?s, ?e, rest::binary>>, stk, key_fn, copy?),
    do: ret_val(rest, false, stk, key_fn, copy?)

  defp parse_value(<<?n, ?u, ?l, ?l, rest::binary>>, stk, key_fn, copy?),
    do: ret_val(rest, nil, stk, key_fn, copy?)

  defp parse_value(<<?-, ?0, rest::binary>> = bin, stk, key_fn, copy?) do
    {val, after_num, _pos} = NumberParser.parse_neg_zero(rest, bin, 0)
    ret_val(after_num, val, stk, key_fn, copy?)
  end

  defp parse_value(<<?-, d, rest::binary>> = bin, stk, key_fn, copy?) when d in ?1..?9 do
    {val, after_num, _pos} = NumberParser.parse_neg_int(rest, d - ?0, bin, 0, 2)
    ret_val(after_num, val, stk, key_fn, copy?)
  end

  defp parse_value(<<?0, rest::binary>> = bin, stk, key_fn, copy?) do
    {val, after_num, _pos} = NumberParser.parse_zero(rest, bin, 0)
    ret_val(after_num, val, stk, key_fn, copy?)
  end

  defp parse_value(<<d, rest::binary>> = bin, stk, key_fn, copy?) when d in ?1..?9 do
    {val, after_num, _pos} = NumberParser.parse_pos_int(rest, d - ?0, bin, 0, 1)
    ret_val(after_num, val, stk, key_fn, copy?)
  end

  defp parse_value(<<>>, _stk, _key_fn, _copy?), do: throw(:unexpected_end_of_buffer)
  defp parse_value(other, _stk, _key_fn, _copy?), do: throw({:unexpected_token, other})

  defp parse_obj_start(<<?}, rest::binary>>, stk, key_fn, copy?),
    do: ret_val(rest, %{}, stk, key_fn, copy?)

  defp parse_obj_start(bin, stk, key_fn, copy?),
    do: parse_obj_key(bin, [], stk, key_fn, copy?)

  defp parse_obj_key(<<?", _::binary>> = bin, acc, stk, key_fn, copy?) do
    {raw_key, rest} = parse_string!(bin)
    key = key_fn.(raw_key)
    parse_colon(skip_ws(rest), key, acc, stk, key_fn, copy?)
  end

  defp parse_obj_key(<<>>, _acc, _stk, _key_fn, _copy?), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_key(other, _acc, _stk, _key_fn, _copy?), do: throw({:unexpected_token, other})

  defp parse_colon(<<?:, rest::binary>>, key, acc, stk, key_fn, copy?) do
    parse_value(skip_ws(rest), [:obj, key, acc | stk], key_fn, copy?)
  end

  defp parse_colon(<<>>, _key, _acc, _stk, _key_fn, _copy?), do: throw(:unexpected_end_of_buffer)

  defp parse_colon(other, _key, _acc, _stk, _key_fn, _copy?),
    do: throw({:unexpected_token, other})

  defp parse_obj_rest(<<?,, rest::binary>>, acc, stk, key_fn, copy?) do
    parse_obj_key(skip_ws(rest), acc, stk, key_fn, copy?)
  end

  defp parse_obj_rest(<<?}, rest::binary>>, acc, stk, key_fn, copy?) do
    ret_val(rest, :maps.from_list(:lists.reverse(acc)), stk, key_fn, copy?)
  end

  defp parse_obj_rest(<<>>, _acc, _stk, _key_fn, _copy?), do: throw(:unexpected_end_of_buffer)
  defp parse_obj_rest(other, _acc, _stk, _key_fn, _copy?), do: throw({:unexpected_token, other})

  defp parse_arr_start(<<?], rest::binary>>, stk, key_fn, copy?),
    do: ret_val(rest, [], stk, key_fn, copy?)

  defp parse_arr_start(bin, stk, key_fn, copy?),
    do: parse_value(bin, [:arr, [] | stk], key_fn, copy?)

  defp parse_arr_rest(<<?,, rest::binary>>, acc, stk, key_fn, copy?) do
    parse_value(skip_ws(rest), [:arr, acc | stk], key_fn, copy?)
  end

  defp parse_arr_rest(<<?], rest::binary>>, acc, stk, key_fn, copy?) do
    ret_val(rest, :lists.reverse(acc), stk, key_fn, copy?)
  end

  defp parse_arr_rest(<<>>, _acc, _stk, _key_fn, _copy?), do: throw(:unexpected_end_of_buffer)
  defp parse_arr_rest(other, _acc, _stk, _key_fn, _copy?), do: throw({:unexpected_token, other})

  defp ret_val(rest, val, [], _key_fn, _copy?), do: {val, rest}

  defp ret_val(rest, val, [:obj, key, acc | stk], key_fn, copy?) do
    parse_obj_rest(skip_ws(rest), [{key, val} | acc], stk, key_fn, copy?)
  end

  defp ret_val(rest, val, [:arr, acc | stk], key_fn, copy?) do
    parse_arr_rest(skip_ws(rest), [val | acc], stk, key_fn, copy?)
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
