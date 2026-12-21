defmodule ExJSON.Parser.Options do
  @moduledoc false
  @dialyzer :no_improper_lists

  import Bitwise
  import ExJSON.Parser.SWAR

  alias ExJSON.Decoder.UnexpectedEndOfBufferError
  alias ExJSON.Decoder.UnexpectedTokenError
  alias ExJSON.OrderedObject
  alias ExJSON.Parser.Number, as: NumberParser
  alias ExJSON.Parser.String, as: StringParser

  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @add60_7 0x60606060606060
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C
  @seg_limit 0x8000000
  @seg_mask27 0x7FFFFFF
  @seg_esc_lit {"/", "\n", "\"", "\\", "\t", "\r", "\b", "\f", "//"}

  @pow10 {1.0, 1.0e1, 1.0e2, 1.0e3, 1.0e4, 1.0e5, 1.0e6, 1.0e7, 1.0e8, 1.0e9, 1.0e10, 1.0e11,
          1.0e12, 1.0e13, 1.0e14, 1.0e15, 1.0e16, 1.0e17, 1.0e18, 1.0e19, 1.0e20, 1.0e21, 1.0e22}

  @type key_mode :: :strings | :copy | :atoms | :atoms! | (binary() -> term())
  @type config :: {key_mode(), boolean(), :maps | :ordered_objects, :native | :decimals}

  @compile {:inline,
            convert_key: 2,
            maybe_copy: 2,
            finish_obj: 3,
            finish_arr: 1,
            finish_key_slice: 8,
            finish_str_slice: 6,
            push_str_seg: 7,
            seg_p: 2,
            seg_e: 1,
            build_str_segs: 4,
            ret_val: 6}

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
    {val, rest, _pos} = parse_root(bin, bin, 0, cfg)
    finish_decode(skip_trailing_ws(rest), val)
  catch
    :throw, {:unexpected_token, token, _pos} -> {:error, {:unexpected_token, token}}
    :throw, reason -> {:error, reason}
  end

  def decode(charlist, cfg) when is_list(charlist) do
    case charlist_to_binary(charlist) do
      {:ok, binary} -> binary |> decode(cfg) |> format_charlist_result()
      :error -> {:error, {:unexpected_token, charlist}}
    end
  end

  def decode(bitstring, _cfg), do: {:error, {:unexpected_token, bitstring}}

  @spec decode!(binary() | list() | bitstring(), config()) :: term()
  def decode!(bin, cfg) when is_binary(bin) do
    {val, rest, _pos} = parse_root(bin, bin, 0, cfg)

    case skip_trailing_ws(rest) do
      <<>> ->
        val

      other ->
        raise UnexpectedTokenError,
          token: other,
          position: UnexpectedTokenError.token_position(bin, other)
    end
  catch
    :throw, :unexpected_end_of_buffer ->
      raise UnexpectedEndOfBufferError, position: byte_size(bin)

    :throw, {:unexpected_token, tok, pos} ->
      raise UnexpectedTokenError, token: tok, position: pos

    :throw, {:unexpected_token, tok} ->
      raise UnexpectedTokenError,
        token: tok,
        position: UnexpectedTokenError.token_position(bin, tok)
  end

  def decode!(charlist, cfg) when is_list(charlist) do
    case charlist_to_binary(charlist) do
      {:ok, binary} -> decode_charlist!(binary, cfg)
      :error -> raise UnexpectedTokenError, token: charlist
    end
  end

  def decode!(bitstring, _cfg), do: raise(UnexpectedTokenError, token: bitstring)

  defp decode_charlist!(binary, cfg) do
    decode!(binary, cfg)
  rescue
    e in UnexpectedTokenError ->
      tok_out = if is_binary(e.token), do: to_charlist(e.token), else: e.token
      reraise %{e | token: tok_out}, __STACKTRACE__
  end

  defp parse_opts_loop([{:keys, mode} | rest], _k, s, o, f)
       when mode in [:strings, :copy, :atoms, :atoms!] or is_function(mode, 1),
       do: parse_opts_loop(rest, mode, s, o, f)

  defp parse_opts_loop([{:keys, other} | _], _k, _s, _o, _f) do
    raise ArgumentError,
          "invalid :keys option: #{inspect(other)} " <>
            "(expected :strings, :copy, :atoms, :atoms!, or a 1-arity function)"
  end

  defp parse_opts_loop([{:strings, mode} | rest], k, _s, o, f) when mode in [:reference, :copy],
    do: parse_opts_loop(rest, k, mode, o, f)

  defp parse_opts_loop([{:strings, other} | _], _k, _s, _o, _f) do
    raise ArgumentError,
          "invalid :strings option: #{inspect(other)} (expected :reference or :copy)"
  end

  defp parse_opts_loop([{:objects, mode} | rest], k, s, _o, f)
       when mode in [:maps, :ordered_objects],
       do: parse_opts_loop(rest, k, s, mode, f)

  defp parse_opts_loop([{:objects, other} | _], _k, _s, _o, _f) do
    raise ArgumentError,
          "invalid :objects option: #{inspect(other)} (expected :maps or :ordered_objects)"
  end

  defp parse_opts_loop([{:floats, :native} | rest], k, s, o, _f),
    do: parse_opts_loop(rest, k, s, o, :native)

  defp parse_opts_loop([{:floats, :decimals} | rest], k, s, o, _f) do
    ensure_decimal_available!()
    parse_opts_loop(rest, k, s, o, :decimals)
  end

  defp parse_opts_loop([{:floats, other} | _], _k, _s, _o, _f) do
    raise ArgumentError,
          "invalid :floats option: #{inspect(other)} (expected :native or :decimals)"
  end

  defp parse_opts_loop([{key, _} | _], _k, _s, _o, _f),
    do: raise(ArgumentError, "unknown decode option: #{inspect(key)}")

  defp parse_opts_loop([], :strings, :reference, :maps, :native), do: :default

  defp parse_opts_loop([], keys, strings, objects, floats) do
    copy? = strings == :copy
    {normalize_key_mode(keys, copy?), copy?, objects, floats}
  end

  if Code.ensure_loaded?(Decimal) do
    defp ensure_decimal_available!, do: :ok
  else
    defp ensure_decimal_available! do
      raise ArgumentError, "decimal library not found, :decimals option not available"
    end
  end

  defp normalize_key_mode(:strings, false), do: :strings
  defp normalize_key_mode(:strings, true), do: :copy
  defp normalize_key_mode(:copy, _copy?), do: :copy
  defp normalize_key_mode(:atoms, _copy?), do: :atoms
  defp normalize_key_mode(:atoms!, _copy?), do: :atoms!
  defp normalize_key_mode(fun, false), do: fun
  defp normalize_key_mode(fun, true), do: fn key -> fun.(:binary.copy(key)) end

  defp convert_key(str, :strings), do: str
  defp convert_key(str, :copy), do: :binary.copy(str)
  defp convert_key(str, :atoms), do: :erlang.binary_to_atom(str, :utf8)
  defp convert_key(str, :atoms!), do: :erlang.binary_to_existing_atom(str, :utf8)
  defp convert_key(str, fun), do: fun.(str)

  defp maybe_copy(str, false), do: str
  defp maybe_copy(str, true), do: :binary.copy(str)

  defp finish_decode(<<>>, val), do: {:ok, val}
  defp finish_decode(other, _val), do: {:error, {:unexpected_token, other}}

  # Match-context-reusing entry and tagless manual continuation stack.
  defp parse_root(<<r::binary>>, o, p, cfg), do: parse_val(r, o, p, [], cfg)

  defp ret_val(r, val, _o, p, [], _cfg), do: {val, r, p}

  defp ret_val(r, val, o, p, [a | st], cfg) when is_list(a),
    do: arr_next(r, o, p, [val | a], st, cfg)

  defp ret_val(r, val, o, p, [n, k, a | st], cfg),
    do: obj_next(r, o, p, [{k, val} | a], n + 1, st, cfg)

  defp ret_val_bin(r, val, _o, p, [], _cfg), do: {val, r, p}

  defp ret_val_bin(r, val, o, p, [a | st], cfg) when is_list(a),
    do: arr_next_bin(r, o, p, [val | a], st, cfg)

  defp ret_val_bin(r, val, o, p, [n, k, a | st], cfg),
    do: obj_next_bin(r, o, p, [{k, val} | a], n + 1, st, cfg)

  defp arr_next_bin(<<r::binary>>, o, p, a, st, cfg), do: arr_next(r, o, p, a, st, cfg)
  defp obj_next_bin(<<r::binary>>, o, p, a, n, st, cfg), do: obj_next(r, o, p, a, n, st, cfg)

  defp parse_colon_bin(<<r::binary>>, o, p, k, a, n, st, cfg),
    do: parse_colon(r, o, p, k, a, n, st, cfg)

  # Value dispatcher
  defp parse_val(<<?", r::binary>>, o, p, st, cfg), do: scan_str(r, o, p + 1, 0, st, cfg)
  defp parse_val(<<?{, r::binary>>, o, p, st, cfg), do: obj_start(r, o, p + 1, st, cfg)
  defp parse_val(<<?[, r::binary>>, o, p, st, cfg), do: arr_start(r, o, p + 1, st, cfg)
  defp parse_val(<<"true", r::binary>>, o, p, st, cfg), do: ret_val(r, true, o, p + 4, st, cfg)
  defp parse_val(<<"false", r::binary>>, o, p, st, cfg), do: ret_val(r, false, o, p + 5, st, cfg)
  defp parse_val(<<"null", r::binary>>, o, p, st, cfg), do: ret_val(r, nil, o, p + 4, st, cfg)

  defp parse_val(<<d, r::binary>>, o, p, st, cfg) when d in ?1..?9,
    do: parse_pos_int(r, d - ?0, 1, o, p, st, cfg)

  defp parse_val(<<?0, r::binary>>, o, p, st, cfg), do: parse_zero(r, o, p, st, cfg)

  defp parse_val(<<?-, ?0, r::binary>>, o, p, st, {_k, _c, _o, :native} = cfg) do
    {val, after_num, next_p} = NumberParser.parse_neg_zero(r, o, p)
    ret_val_bin(after_num, val, o, next_p, st, cfg)
  end

  defp parse_val(<<?-, d, r::binary>>, o, p, st, {_k, _c, _o, :native} = cfg) when d in ?1..?9 do
    {val, after_num, next_p} = NumberParser.parse_neg_int(r, d - ?0, o, p, 2)
    ret_val_bin(after_num, val, o, next_p, st, cfg)
  end

  defp parse_val(<<?-, ?0, r::binary>>, o, p, st, {_k, _c, _o, :decimals} = cfg),
    do: parse_neg_dec_zero(r, o, p, st, cfg)

  defp parse_val(<<?-, d, r::binary>>, o, p, st, {_k, _c, _o, :decimals} = cfg)
       when d in ?1..?9,
       do: parse_neg_dec_int(r, d - ?0, 2, o, p, st, cfg)

  defp parse_val(<<"        ", r::binary>>, o, p, st, cfg), do: parse_val(r, o, p + 8, st, cfg)
  defp parse_val(<<"    ", r::binary>>, o, p, st, cfg), do: parse_val(r, o, p + 4, st, cfg)
  defp parse_val(<<"  ", r::binary>>, o, p, st, cfg), do: parse_val(r, o, p + 2, st, cfg)

  defp parse_val(<<ws, r::binary>>, o, p, st, cfg) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_val(r, o, p + 1, st, cfg)

  defp parse_val(<<>>, _o, _p, _st, _cfg), do: throw(:unexpected_end_of_buffer)
  defp parse_val(other, _o, _p, _st, _cfg), do: throw({:unexpected_token, other})

  # Objects
  defp obj_start(<<?", r::binary>>, o, p, st, cfg), do: scan_key(r, o, p + 1, 0, [], 0, st, cfg)

  defp obj_start(<<?}, r::binary>>, o, p, st, {_k, _c, :maps, _f} = cfg),
    do: ret_val(r, %{}, o, p + 1, st, cfg)

  defp obj_start(<<?}, r::binary>>, o, p, st, {_k, _c, :ordered_objects, _f} = cfg),
    do: ret_val(r, %OrderedObject{values: []}, o, p + 1, st, cfg)

  defp obj_start(<<"\n    ", r::binary>>, o, p, st, cfg), do: obj_start(r, o, p + 5, st, cfg)
  defp obj_start(<<"\n  ", r::binary>>, o, p, st, cfg), do: obj_start(r, o, p + 3, st, cfg)
  defp obj_start(<<"    ", r::binary>>, o, p, st, cfg), do: obj_start(r, o, p + 4, st, cfg)
  defp obj_start(<<"  ", r::binary>>, o, p, st, cfg), do: obj_start(r, o, p + 2, st, cfg)

  defp obj_start(<<ws, r::binary>>, o, p, st, cfg) when ws in [?\s, ?\n, ?\r, ?\t],
    do: obj_start(r, o, p + 1, st, cfg)

  defp obj_start(<<>>, _o, _p, _st, _cfg), do: throw(:unexpected_end_of_buffer)
  defp obj_start(other, _o, _p, _st, _cfg), do: throw({:unexpected_token, other})

  defp obj_next_key(<<?", r::binary>>, o, p, a, n, st, cfg),
    do: scan_key(r, o, p + 1, 0, a, n, st, cfg)

  defp obj_next_key(<<"\n    ", r::binary>>, o, p, a, n, st, cfg),
    do: obj_next_key(r, o, p + 5, a, n, st, cfg)

  defp obj_next_key(<<"\n  ", r::binary>>, o, p, a, n, st, cfg),
    do: obj_next_key(r, o, p + 3, a, n, st, cfg)

  defp obj_next_key(<<"    ", r::binary>>, o, p, a, n, st, cfg),
    do: obj_next_key(r, o, p + 4, a, n, st, cfg)

  defp obj_next_key(<<"  ", r::binary>>, o, p, a, n, st, cfg),
    do: obj_next_key(r, o, p + 2, a, n, st, cfg)

  defp obj_next_key(<<ws, r::binary>>, o, p, a, n, st, cfg) when ws in [?\s, ?\n, ?\r, ?\t],
    do: obj_next_key(r, o, p + 1, a, n, st, cfg)

  defp obj_next_key(<<>>, _o, _p, _a, _n, _st, _cfg), do: throw(:unexpected_end_of_buffer)
  defp obj_next_key(other, _o, _p, _a, _n, _st, _cfg), do: throw({:unexpected_token, other})

  defp parse_colon(<<?:, ?\s, ?", r::binary>>, o, p, k, a, n, st, cfg),
    do: scan_str(r, o, p + 3, 0, [n, k, a | st], cfg)

  defp parse_colon(<<?:, ?", r::binary>>, o, p, k, a, n, st, cfg),
    do: scan_str(r, o, p + 2, 0, [n, k, a | st], cfg)

  defp parse_colon(<<?:, ?\s, r::binary>>, o, p, k, a, n, st, cfg),
    do: parse_val(r, o, p + 2, [n, k, a | st], cfg)

  defp parse_colon(<<?:, r::binary>>, o, p, k, a, n, st, cfg),
    do: parse_val(r, o, p + 1, [n, k, a | st], cfg)

  defp parse_colon(<<ws, r::binary>>, o, p, k, a, n, st, cfg) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_colon(r, o, p + 1, k, a, n, st, cfg)

  defp parse_colon(<<>>, _o, _p, _k, _a, _n, _st, _cfg), do: throw(:unexpected_end_of_buffer)
  defp parse_colon(other, _o, _p, _k, _a, _n, _st, _cfg), do: throw({:unexpected_token, other})

  defp obj_next(<<?,, ?", r::binary>>, o, p, a, n, st, cfg),
    do: scan_key(r, o, p + 2, 0, a, n, st, cfg)

  defp obj_next(<<?,, r::binary>>, o, p, a, n, st, cfg),
    do: obj_next_key(r, o, p + 1, a, n, st, cfg)

  defp obj_next(<<?}, r::binary>>, o, p, a, n, st, {_k, _c, objs, _f} = cfg),
    do: ret_val(r, finish_obj(a, n, objs), o, p + 1, st, cfg)

  defp obj_next(<<"\n    ", r::binary>>, o, p, a, n, st, cfg),
    do: obj_next(r, o, p + 5, a, n, st, cfg)

  defp obj_next(<<"\n  ", r::binary>>, o, p, a, n, st, cfg),
    do: obj_next(r, o, p + 3, a, n, st, cfg)

  defp obj_next(<<"    ", r::binary>>, o, p, a, n, st, cfg),
    do: obj_next(r, o, p + 4, a, n, st, cfg)

  defp obj_next(<<"  ", r::binary>>, o, p, a, n, st, cfg),
    do: obj_next(r, o, p + 2, a, n, st, cfg)

  defp obj_next(<<ws, r::binary>>, o, p, a, n, st, cfg) when ws in [?\s, ?\n, ?\r, ?\t],
    do: obj_next(r, o, p + 1, a, n, st, cfg)

  defp obj_next(<<>>, _o, _p, _a, _n, _st, _cfg), do: throw(:unexpected_end_of_buffer)
  defp obj_next(other, _o, _p, _a, _n, _st, _cfg), do: throw({:unexpected_token, other})

  defp finish_obj(a, n, :maps) do
    map = :maps.from_list(a)
    if map_size(map) == n, do: map, else: :maps.from_list(:lists.reverse(a))
  end

  defp finish_obj(a, _n, :ordered_objects), do: %OrderedObject{values: :lists.reverse(a)}

  # Arrays
  defp arr_start(<<?], r::binary>>, o, p, st, cfg), do: ret_val(r, [], o, p + 1, st, cfg)
  defp arr_start(<<?", r::binary>>, o, p, st, cfg), do: scan_str(r, o, p + 1, 0, [[] | st], cfg)
  defp arr_start(<<?{, r::binary>>, o, p, st, cfg), do: obj_start(r, o, p + 1, [[] | st], cfg)
  defp arr_start(<<"\n    ", r::binary>>, o, p, st, cfg), do: arr_start(r, o, p + 5, st, cfg)
  defp arr_start(<<"\n  ", r::binary>>, o, p, st, cfg), do: arr_start(r, o, p + 3, st, cfg)
  defp arr_start(<<"    ", r::binary>>, o, p, st, cfg), do: arr_start(r, o, p + 4, st, cfg)
  defp arr_start(<<"  ", r::binary>>, o, p, st, cfg), do: arr_start(r, o, p + 2, st, cfg)

  defp arr_start(<<ws, r::binary>>, o, p, st, cfg) when ws in [?\s, ?\n, ?\r, ?\t],
    do: arr_start(r, o, p + 1, st, cfg)

  defp arr_start(b, o, p, st, cfg), do: parse_val(b, o, p, [[] | st], cfg)

  defp arr_next(<<?,, r::binary>>, o, p, a, st, cfg), do: parse_val(r, o, p + 1, [a | st], cfg)

  defp arr_next(<<?], r::binary>>, o, p, a, st, cfg),
    do: ret_val(r, finish_arr(a), o, p + 1, st, cfg)

  defp arr_next(<<"\n    ", r::binary>>, o, p, a, st, cfg), do: arr_next(r, o, p + 5, a, st, cfg)
  defp arr_next(<<"\n  ", r::binary>>, o, p, a, st, cfg), do: arr_next(r, o, p + 3, a, st, cfg)
  defp arr_next(<<"    ", r::binary>>, o, p, a, st, cfg), do: arr_next(r, o, p + 4, a, st, cfg)
  defp arr_next(<<"  ", r::binary>>, o, p, a, st, cfg), do: arr_next(r, o, p + 2, a, st, cfg)

  defp arr_next(<<ws, r::binary>>, o, p, a, st, cfg) when ws in [?\s, ?\n, ?\r, ?\t],
    do: arr_next(r, o, p + 1, a, st, cfg)

  defp arr_next(<<>>, _o, _p, _a, _st, _cfg), do: throw(:unexpected_end_of_buffer)
  defp arr_next(other, _o, _p, _a, _st, _cfg), do: throw({:unexpected_token, other})

  defp finish_arr([a]), do: [a]
  defp finish_arr([b, a]), do: [a, b]
  defp finish_arr([c, b, a]), do: [a, b, c]
  defp finish_arr([d, c, b, a]), do: [a, b, c, d]
  defp finish_arr(acc), do: :lists.reverse(acc)

  # Two-mask 7-byte SWAR object-key scanner (zero :binary.at/2 on unescaped ASCII keys).
  defp scan_key(<<w::56, r::binary>> = b, o, s, l, a, n, st, cfg) do
    if (w &&& @high7) == 0 do
      q_ok = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = w + @add60_7 &&& bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (q_ok &&& ok_b) == @high7 -> scan_key(r, o, s, l + 7, a, n, st, cfg)
        ok_b == @high7 -> dispatch_hit(b, q_ok, :finish_key_slice, o, s, l, [a, n, st, cfg])
        true -> scan_key_tail(b, o, s, l, a, n, st, cfg)
      end
    else
      scan_key_tail(b, o, s, l, a, n, st, cfg)
    end
  end

  defp scan_key(b, o, s, l, a, n, st, cfg), do: scan_key_tail(b, o, s, l, a, n, st, cfg)

  defp finish_key_slice(r, o, s, l, a, n, st, {km, _c, _o, _f} = cfg) do
    parse_colon(r, o, s + l + 1, convert_key(binary_part(o, s, l), km), a, n, st, cfg)
  end

  defp scan_key_tail(<<?", r::binary>>, o, s, l, a, n, st, {km, _c, _o, _f} = cfg) do
    parse_colon(r, o, s + l + 1, convert_key(binary_part(o, s, l), km), a, n, st, cfg)
  end

  defp scan_key_tail(<<?\\, r::binary>>, o, s, l, a, n, st, {km, _c, _o, _f} = cfg) do
    {raw, after_str, next_p} = StringParser.scan_escaped(r, o, s, l)
    parse_colon_bin(after_str, o, next_p, convert_key(raw, km), a, n, st, cfg)
  end

  defp scan_key_tail(<<c, r::binary>>, o, s, l, a, n, st, cfg) when c >= 0x20 and c < 0x80,
    do: scan_key_tail(r, o, s, l + 1, a, n, st, cfg)

  defp scan_key_tail(<<c, _::binary>> = b, o, s, l, a, n, st, {km, _c, _o, _f} = cfg)
       when c >= 0x80 do
    {raw, after_str, next_p} = StringParser.scan_utf8(b, o, s, l)
    parse_colon_bin(after_str, o, next_p, convert_key(raw, km), a, n, st, cfg)
  end

  defp scan_key_tail(<<>>, _o, _s, _l, _a, _n, _st, _cfg), do: throw(:unexpected_end_of_buffer)
  defp scan_key_tail(other, _o, _s, _l, _a, _n, _st, _cfg), do: throw({:unexpected_token, other})

  # Three-mask 7-byte SWAR string scanner + in-module 1..4 simple-escape fast path.
  defp scan_str(<<w::56, r::binary>> = b, o, s, l, st, cfg) do
    if (w &&& @high7) == 0 do
      ok_c = w + @add60_7 &&& @high7
      ok_q = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (ok_c &&& ok_q &&& ok_b) == @high7 ->
          scan_str(r, o, s, l + 7, st, cfg)

        ok_q < ok_b and ok_q < ok_c ->
          dispatch_hit(b, ok_q, :finish_str_slice, o, s, l, [st, cfg])

        ok_b < ok_q and ok_b < ok_c ->
          dispatch_hit(b, ok_b, :scan_str_bs, o, s, l, [st, cfg])

        true ->
          scan_str_tail(b, o, s, l, st, cfg)
      end
    else
      scan_str_tail(b, o, s, l, st, cfg)
    end
  end

  defp scan_str(b, o, s, l, st, cfg), do: scan_str_tail(b, o, s, l, st, cfg)

  defp finish_str_slice(r, o, s, l, [], {_km, copy?, _o, _f}),
    do: {maybe_copy(binary_part(o, s, l), copy?), r, s + l + 1}

  defp finish_str_slice(r, o, s, l, [a | st], {_km, copy?, _o, _f} = cfg) when is_list(a),
    do: arr_next(r, o, s + l + 1, [maybe_copy(binary_part(o, s, l), copy?) | a], st, cfg)

  defp finish_str_slice(r, o, s, l, [n, k, a | st], {_km, copy?, _o, _f} = cfg) do
    obj_next(
      r,
      o,
      s + l + 1,
      [{k, maybe_copy(binary_part(o, s, l), copy?)} | a],
      n + 1,
      st,
      cfg
    )
  end

  defp scan_str_tail(<<c, r::binary>>, o, s, l, st, cfg)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_str_tail(r, o, s, l + 1, st, cfg)

  defp scan_str_tail(<<?", r::binary>>, o, s, l, st, {_km, copy?, _o, _f} = cfg) do
    ret_val(r, maybe_copy(binary_part(o, s, l), copy?), o, s + l + 1, st, cfg)
  end

  defp scan_str_tail(<<?\\, r::binary>>, o, s, l, st, cfg),
    do: scan_str_bs(r, o, s, l, st, cfg)

  defp scan_str_tail(<<c, _::binary>> = b, o, s, l, st, {_km, copy?, _o, _f} = cfg)
       when c >= 0x80 do
    {raw, after_str, next_p} = StringParser.scan_utf8(b, o, s, l)
    ret_val_bin(after_str, maybe_copy(raw, copy?), o, next_p, st, cfg)
  end

  defp scan_str_tail(<<>>, _o, _s, _l, _st, _cfg), do: throw(:unexpected_end_of_buffer)
  defp scan_str_tail(other, _o, _s, _l, _st, _cfg), do: throw({:unexpected_token, other})

  defp scan_str_bs(<<?/, ?\\, ?/, r::binary>>, o, s, l, st, cfg)
       when s < @seg_limit and l < @seg_limit,
       do: scan_str_esc(r, o, (s + l + 4) <<< 27, s <<< 31 ||| l <<< 4 ||| 8, st, cfg)

  defp scan_str_bs(<<?/, r::binary>>, o, s, l, st, cfg)
       when s < @seg_limit and l < @seg_limit,
       do: scan_str_esc(r, o, (s + l + 2) <<< 27, s <<< 31 ||| l <<< 4, st, cfg)

  defp scan_str_bs(<<?n, r::binary>>, o, s, l, st, cfg)
       when s < @seg_limit and l < @seg_limit,
       do: scan_str_esc(r, o, (s + l + 2) <<< 27, s <<< 31 ||| l <<< 4 ||| 1, st, cfg)

  defp scan_str_bs(<<?", r::binary>>, o, s, l, st, cfg)
       when s < @seg_limit and l < @seg_limit,
       do: scan_str_esc(r, o, (s + l + 2) <<< 27, s <<< 31 ||| l <<< 4 ||| 2, st, cfg)

  defp scan_str_bs(<<?\\, r::binary>>, o, s, l, st, cfg)
       when s < @seg_limit and l < @seg_limit,
       do: scan_str_esc(r, o, (s + l + 2) <<< 27, s <<< 31 ||| l <<< 4 ||| 3, st, cfg)

  defp scan_str_bs(<<?t, r::binary>>, o, s, l, st, cfg)
       when s < @seg_limit and l < @seg_limit,
       do: scan_str_esc(r, o, (s + l + 2) <<< 27, s <<< 31 ||| l <<< 4 ||| 4, st, cfg)

  defp scan_str_bs(<<?r, r::binary>>, o, s, l, st, cfg)
       when s < @seg_limit and l < @seg_limit,
       do: scan_str_esc(r, o, (s + l + 2) <<< 27, s <<< 31 ||| l <<< 4 ||| 5, st, cfg)

  defp scan_str_bs(<<?b, r::binary>>, o, s, l, st, cfg)
       when s < @seg_limit and l < @seg_limit,
       do: scan_str_esc(r, o, (s + l + 2) <<< 27, s <<< 31 ||| l <<< 4 ||| 6, st, cfg)

  defp scan_str_bs(<<?f, r::binary>>, o, s, l, st, cfg)
       when s < @seg_limit and l < @seg_limit,
       do: scan_str_esc(r, o, (s + l + 2) <<< 27, s <<< 31 ||| l <<< 4 ||| 7, st, cfg)

  defp scan_str_bs(r, o, s, l, st, {_km, copy?, _o, _f} = cfg) do
    {raw, after_str, next_p} = StringParser.scan_escaped(r, o, s, l)
    ret_val_bin(after_str, maybe_copy(raw, copy?), o, next_p, st, cfg)
  end

  defp scan_str_esc(<<w::56, r::binary>> = b, o, sl, segs, st, cfg) do
    if (w &&& @high7) == 0 do
      ok_c = w + @add60_7 &&& @high7
      ok_q = bxor(w, @quot7) + @low7 &&& @high7
      ok_b = bxor(w, @bslh7) + @low7 &&& @high7

      cond do
        (ok_c &&& ok_q &&& ok_b) == @high7 ->
          scan_str_esc(r, o, sl + 7, segs, st, cfg)

        ok_b < ok_q and ok_b < ok_c ->
          dispatch_hit(b, ok_b, :scan_str_esc_bs, o, segs, sl, [st, cfg])

        ok_q < ok_b and ok_q < ok_c ->
          dispatch_hit(b, ok_q, :finish_str_segs_sl, o, segs, sl, [st, cfg])

        true ->
          scan_str_esc_tail(b, o, sl, segs, st, cfg)
      end
    else
      scan_str_esc_tail(b, o, sl, segs, st, cfg)
    end
  end

  defp scan_str_esc(b, o, sl, segs, st, cfg), do: scan_str_esc_tail(b, o, sl, segs, st, cfg)

  defp scan_str_esc_tail(<<c, r::binary>>, o, sl, segs, st, cfg)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_str_esc_tail(r, o, sl + 1, segs, st, cfg)

  defp scan_str_esc_tail(<<?", r::binary>>, o, sl, segs, st, cfg),
    do: finish_str_segs_sl(r, o, segs, sl, st, cfg)

  defp scan_str_esc_tail(<<?\\, r::binary>>, o, sl, segs, st, cfg),
    do: scan_str_esc_bs(r, o, segs, sl, st, cfg)

  defp scan_str_esc_tail(<<c, _::binary>> = b, o, sl, segs, st, {_km, copy?, _o, _f} = cfg)
       when c >= 0x80 do
    s = sl >>> 27
    l = sl &&& @seg_mask27

    {raw, after_str, next_p} =
      StringParser.scan_escaped_utf8(b, o, s, l, build_str_segs(segs, o, 0, 0))

    ret_val_bin(after_str, maybe_copy(raw, copy?), o, next_p, st, cfg)
  end

  defp scan_str_esc_tail(<<>>, _o, _sl, _segs, _st, _cfg), do: throw(:unexpected_end_of_buffer)
  defp scan_str_esc_tail(other, _o, _sl, _segs, _st, _cfg), do: throw({:unexpected_token, other})

  defp scan_str_esc_bs(<<?/, ?\\, ?/, r::binary>>, o, segs, sl, st, cfg),
    do: push_str_seg(r, o, sl, 8, segs, st, cfg)

  defp scan_str_esc_bs(<<?/, r::binary>>, o, segs, sl, st, cfg),
    do: push_str_seg(r, o, sl, 0, segs, st, cfg)

  defp scan_str_esc_bs(<<?n, r::binary>>, o, segs, sl, st, cfg),
    do: push_str_seg(r, o, sl, 1, segs, st, cfg)

  defp scan_str_esc_bs(<<?", r::binary>>, o, segs, sl, st, cfg),
    do: push_str_seg(r, o, sl, 2, segs, st, cfg)

  defp scan_str_esc_bs(<<?\\, r::binary>>, o, segs, sl, st, cfg),
    do: push_str_seg(r, o, sl, 3, segs, st, cfg)

  defp scan_str_esc_bs(<<?t, r::binary>>, o, segs, sl, st, cfg),
    do: push_str_seg(r, o, sl, 4, segs, st, cfg)

  defp scan_str_esc_bs(<<?r, r::binary>>, o, segs, sl, st, cfg),
    do: push_str_seg(r, o, sl, 5, segs, st, cfg)

  defp scan_str_esc_bs(<<?b, r::binary>>, o, segs, sl, st, cfg),
    do: push_str_seg(r, o, sl, 6, segs, st, cfg)

  defp scan_str_esc_bs(<<?f, r::binary>>, o, segs, sl, st, cfg),
    do: push_str_seg(r, o, sl, 7, segs, st, cfg)

  defp scan_str_esc_bs(r, o, segs, sl, st, {_km, copy?, _o, _f} = cfg) do
    s = sl >>> 27
    l = sl &&& @seg_mask27

    {raw, after_str, next_p} =
      StringParser.scan_escaped_acc(r, o, s, l, build_str_segs(segs, o, 0, 0))

    ret_val_bin(after_str, maybe_copy(raw, copy?), o, next_p, st, cfg)
  end

  defp push_str_seg(r, o, sl, idx, segs, st, cfg) do
    s = sl >>> 27
    l = sl &&& @seg_mask27
    adv = if idx == 8, do: 4, else: 2

    if s < @seg_limit and l < @seg_limit do
      f = s <<< 31 ||| l <<< 4 ||| idx

      case segs do
        f1 when is_integer(f1) ->
          scan_str_esc(r, o, (s + l + adv) <<< 27, [f | f1], st, cfg)

        [f2 | f1] when is_integer(f1) ->
          scan_str_esc(r, o, (s + l + adv) <<< 27, [f, f2 | f1], st, cfg)

        [f3, f2 | f1] when is_integer(f1) ->
          scan_str_esc(r, o, (s + l + adv) <<< 27, [f, f3, f2 | f1], st, cfg)

        _ ->
          overflow_str_seg(r, o, s, l, adv, idx, segs, {st, cfg})
      end
    else
      overflow_str_seg(r, o, s, l, adv, idx, segs, {st, cfg})
    end
  end

  defp overflow_str_seg(r, o, s, l, adv, idx, segs, {st, cfg}) do
    acc = <<build_str_segs(segs, o, s, l)::binary, elem(@seg_esc_lit, idx)::binary>>
    {raw, after_str, next_p} = StringParser.scan_escaped_scan(r, o, s + l + adv, acc)
    {_km, copy?, _o, _f} = cfg
    ret_val_bin(after_str, maybe_copy(raw, copy?), o, next_p, st, cfg)
  end

  defp finish_str_segs_sl(<<?,, ?", r::binary>>, o, segs, sl, [n, k, a | st], cfg) do
    s = sl >>> 27
    l = sl &&& @seg_mask27
    scan_key(r, o, s + l + 3, 0, [{k, build_str_segs(segs, o, s, l)} | a], n + 1, st, cfg)
  end

  defp finish_str_segs_sl(
         <<?}, r::binary>>,
         o,
         segs,
         sl,
         [n, k, a | st],
         {_k, _c, objs, _f} = cfg
       ) do
    s = sl >>> 27
    l = sl &&& @seg_mask27
    val = finish_obj([{k, build_str_segs(segs, o, s, l)} | a], n + 1, objs)
    ret_val(r, val, o, s + l + 2, st, cfg)
  end

  defp finish_str_segs_sl(r, o, segs, sl, st, cfg) do
    # build_str_segs constructs a fresh binary (zero sub-binary reference into orig).
    s = sl >>> 27
    l = sl &&& @seg_mask27
    ret_val_bin(r, build_str_segs(segs, o, s, l), o, s + l + 1, st, cfg)
  end

  defp seg_p(o, f), do: binary_part(o, f >>> 31, f >>> 4 &&& @seg_mask27)
  defp seg_e(f), do: elem(@seg_esc_lit, f &&& 15)

  defp build_str_segs(f1, o, s, l) when is_integer(f1),
    do: <<seg_p(o, f1)::binary, seg_e(f1)::binary, binary_part(o, s, l)::binary>>

  defp build_str_segs([f2 | f1], o, s, l) when is_integer(f1) do
    <<seg_p(o, f1)::binary, seg_e(f1)::binary, seg_p(o, f2)::binary, seg_e(f2)::binary,
      binary_part(o, s, l)::binary>>
  end

  defp build_str_segs([f3, f2 | f1], o, s, l) when is_integer(f1) do
    <<seg_p(o, f1)::binary, seg_e(f1)::binary, seg_p(o, f2)::binary, seg_e(f2)::binary,
      seg_p(o, f3)::binary, seg_e(f3)::binary, binary_part(o, s, l)::binary>>
  end

  defp build_str_segs([f4, f3, f2 | f1], o, s, l) do
    <<seg_p(o, f1)::binary, seg_e(f1)::binary, seg_p(o, f2)::binary, seg_e(f2)::binary,
      seg_p(o, f3)::binary, seg_e(f3)::binary, seg_p(o, f4)::binary, seg_e(f4)::binary,
      binary_part(o, s, l)::binary>>
  end

  # Numbers (:native and :decimals with fast direct %Decimal{} construction)
  defp parse_zero(<<e, r::binary>>, o, p, st, {_k, _c, _o, :native} = cfg) when e in [?e, ?E] do
    {val, after_num, next_p} = NumberParser.parse_int_exp(r, o, p, 1, e)
    ret_val_bin(after_num, val, o, next_p, st, cfg)
  end

  defp parse_zero(<<?., d, r::binary>>, o, p, st, {_k, _c, _o, :native} = cfg) when d in ?0..?9,
    do: parse_frac(r, d - ?0, 1, o, p, 3, st, cfg)

  defp parse_zero(<<e, r::binary>>, o, p, st, {_k, _c, _o, :decimals} = cfg) when e in [?e, ?E],
    do: parse_dec_exp_sign(r, o, p, 2, st, cfg)

  defp parse_zero(<<?., d, r::binary>>, o, p, st, {_k, _c, _o, :decimals} = cfg)
       when d in ?0..?9,
       do: parse_dec_frac_fast(r, d - ?0, 1, o, p, 3, st, cfg)

  defp parse_zero(r, o, p, st, cfg), do: ret_val(r, 0, o, p + 1, st, cfg)

  defp parse_pos_int(<<d, r::binary>>, acc, l, o, s, st, cfg) when d in ?0..?9 and l < 18,
    do: parse_pos_int(r, acc * 10 + (d - ?0), l + 1, o, s, st, cfg)

  defp parse_pos_int(<<d, r::binary>>, _acc, l, o, s, st, {_k, _c, _o, :native} = cfg)
       when d in ?0..?9 do
    {val, after_num, next_p} = NumberParser.parse_big_int(r, o, s, l + 1)
    ret_val_bin(after_num, val, o, next_p, st, cfg)
  end

  defp parse_pos_int(<<d, r::binary>>, _acc, l, o, s, st, {_k, _c, _o, :decimals} = cfg)
       when d in ?0..?9,
       do: parse_dec_int(r, o, s, l + 1, st, cfg)

  defp parse_pos_int(<<e, r::binary>>, _acc, l, o, s, st, {_k, _c, _o, :native} = cfg)
       when e in [?e, ?E] do
    {val, after_num, next_p} = NumberParser.parse_int_exp(r, o, s, l, e)
    ret_val_bin(after_num, val, o, next_p, st, cfg)
  end

  defp parse_pos_int(<<?., d, r::binary>>, acc, l, o, s, st, {_k, _c, _o, :native} = cfg)
       when d in ?0..?9 and acc <= 900_719_925_474_099,
       do: parse_frac(r, acc * 10 + (d - ?0), 1, o, s, l + 2, st, cfg)

  defp parse_pos_int(<<?., d, r::binary>>, _acc, l, o, s, st, {_k, _c, _o, :native} = cfg)
       when d in ?0..?9 do
    {val, after_num, next_p} = NumberParser.parse_frac(r, o, s, l + 2)
    ret_val_bin(after_num, val, o, next_p, st, cfg)
  end

  defp parse_pos_int(<<e, r::binary>>, _acc, l, o, s, st, {_k, _c, _o, :decimals} = cfg)
       when e in [?e, ?E],
       do: parse_dec_exp_sign(r, o, s, l + 1, st, cfg)

  defp parse_pos_int(<<?., d, r::binary>>, acc, l, o, s, st, {_k, _c, _o, :decimals} = cfg)
       when d in ?0..?9 and l < 17,
       do: parse_dec_frac_fast(r, acc * 10 + (d - ?0), 1, o, s, l + 2, st, cfg)

  defp parse_pos_int(<<?., d, r::binary>>, _acc, l, o, s, st, {_k, _c, _o, :decimals} = cfg)
       when d in ?0..?9,
       do: parse_dec_frac(r, o, s, l + 2, st, cfg)

  defp parse_pos_int(r, acc, l, o, s, st, cfg), do: ret_val(r, acc, o, s + l, st, cfg)

  defp parse_frac(<<d, r::binary>>, acc, frac, o, s, l, st, cfg)
       when d in ?0..?9 and acc <= 900_719_925_474_099 and frac < 22,
       do: parse_frac(r, acc * 10 + (d - ?0), frac + 1, o, s, l + 1, st, cfg)

  defp parse_frac(<<d, r::binary>>, _acc, _frac, o, s, l, st, cfg) when d in ?0..?9 do
    {val, after_num, next_p} = NumberParser.parse_frac(r, o, s, l + 1)
    ret_val_bin(after_num, val, o, next_p, st, cfg)
  end

  defp parse_frac(<<e, r::binary>>, _acc, _frac, o, s, l, st, cfg) when e in [?e, ?E] do
    {val, after_num, next_p} = NumberParser.parse_exp_sign(r, o, s, l + 1)
    ret_val_bin(after_num, val, o, next_p, st, cfg)
  end

  defp parse_frac(r, acc, frac, o, s, l, st, cfg) do
    val =
      if acc <= 9_007_199_254_740_992,
        do: acc / elem(@pow10, frac),
        else: NumberParser.parse_float!(binary_part(o, s, l), s)

    ret_val(r, val, o, s + l, st, cfg)
  end

  # :decimals fast path (direct %Decimal{} for <= 18 digits without exponent)
  defp parse_neg_dec_zero(<<e, r::binary>>, o, s, st, cfg) when e in [?e, ?E],
    do: parse_dec_exp_sign(r, o, s, 3, st, cfg)

  defp parse_neg_dec_zero(<<?., d, r::binary>>, o, s, st, cfg) when d in ?0..?9,
    do: parse_dec_frac_fast(r, d - ?0, -1, o, s, 4, st, cfg)

  defp parse_neg_dec_zero(r, o, s, st, cfg), do: ret_val(r, 0, o, s + 2, st, cfg)

  defp parse_neg_dec_int(<<d, r::binary>>, acc, l, o, s, st, cfg) when d in ?0..?9 and l < 18,
    do: parse_neg_dec_int(r, acc * 10 + (d - ?0), l + 1, o, s, st, cfg)

  defp parse_neg_dec_int(<<d, r::binary>>, _acc, l, o, s, st, cfg) when d in ?0..?9,
    do: parse_dec_int(r, o, s, l + 1, st, cfg)

  defp parse_neg_dec_int(<<e, r::binary>>, _acc, l, o, s, st, cfg) when e in [?e, ?E],
    do: parse_dec_exp_sign(r, o, s, l + 1, st, cfg)

  defp parse_neg_dec_int(<<?., d, r::binary>>, acc, l, o, s, st, cfg)
       when d in ?0..?9 and l < 18,
       do: parse_dec_frac_fast(r, acc * 10 + (d - ?0), -1, o, s, l + 2, st, cfg)

  defp parse_neg_dec_int(<<?., d, r::binary>>, _acc, l, o, s, st, cfg) when d in ?0..?9,
    do: parse_dec_frac(r, o, s, l + 2, st, cfg)

  defp parse_neg_dec_int(r, acc, l, o, s, st, cfg), do: ret_val(r, -acc, o, s + l, st, cfg)

  defp parse_dec_frac_fast(<<d, r::binary>>, acc, sf, o, s, l, st, cfg)
       when d in ?0..?9 and l < 18 do
    next_sf = if sf > 0, do: sf + 1, else: sf - 1
    parse_dec_frac_fast(r, acc * 10 + (d - ?0), next_sf, o, s, l + 1, st, cfg)
  end

  defp parse_dec_frac_fast(<<d, r::binary>>, _acc, _sf, o, s, l, st, cfg) when d in ?0..?9,
    do: parse_dec_frac(r, o, s, l + 1, st, cfg)

  defp parse_dec_frac_fast(<<e, r::binary>>, _acc, _sf, o, s, l, st, cfg) when e in [?e, ?E],
    do: parse_dec_exp_sign(r, o, s, l + 1, st, cfg)

  defp parse_dec_frac_fast(r, acc, sf, o, s, l, st, cfg) when sf > 0,
    do: ret_val(r, make_decimal(1, acc, -sf), o, s + l, st, cfg)

  defp parse_dec_frac_fast(r, acc, sf, o, s, l, st, cfg),
    do: ret_val(r, make_decimal(-1, acc, sf), o, s + l, st, cfg)

  defp parse_dec_int(<<d, r::binary>>, o, s, l, st, cfg) when d in ?0..?9,
    do: parse_dec_int(r, o, s, l + 1, st, cfg)

  defp parse_dec_int(<<e, r::binary>>, o, s, l, st, cfg) when e in [?e, ?E],
    do: parse_dec_exp_sign(r, o, s, l + 1, st, cfg)

  defp parse_dec_int(<<?., d, r::binary>>, o, s, l, st, cfg) when d in ?0..?9,
    do: parse_dec_frac(r, o, s, l + 2, st, cfg)

  defp parse_dec_int(r, o, s, l, st, cfg),
    do: ret_val(r, :erlang.binary_to_integer(binary_part(o, s, l)), o, s + l, st, cfg)

  defp parse_dec_frac(<<d, r::binary>>, o, s, l, st, cfg) when d in ?0..?9,
    do: parse_dec_frac(r, o, s, l + 1, st, cfg)

  defp parse_dec_frac(<<e, r::binary>>, o, s, l, st, cfg) when e in [?e, ?E],
    do: parse_dec_exp_sign(r, o, s, l + 1, st, cfg)

  defp parse_dec_frac(r, o, s, l, st, cfg),
    do: ret_val(r, parse_decimal!(binary_part(o, s, l), s), o, s + l, st, cfg)

  defp parse_dec_exp_sign(<<sg, d, r::binary>>, o, s, l, st, cfg)
       when sg in [?+, ?-] and d in ?0..?9,
       do: parse_dec_exp_digits(r, o, s, l + 2, st, cfg)

  defp parse_dec_exp_sign(<<d, r::binary>>, o, s, l, st, cfg) when d in ?0..?9,
    do: parse_dec_exp_digits(r, o, s, l + 1, st, cfg)

  defp parse_dec_exp_sign(<<>>, _o, _s, _l, _st, _cfg), do: throw(:unexpected_end_of_buffer)

  defp parse_dec_exp_sign(<<sg>>, _o, _s, _l, _st, _cfg) when sg in [?+, ?-],
    do: throw(:unexpected_end_of_buffer)

  defp parse_dec_exp_sign(other, _o, _s, _l, _st, _cfg), do: throw({:unexpected_token, other})

  defp parse_dec_exp_digits(<<d, r::binary>>, o, s, l, st, cfg) when d in ?0..?9,
    do: parse_dec_exp_digits(r, o, s, l + 1, st, cfg)

  defp parse_dec_exp_digits(r, o, s, l, st, cfg),
    do: ret_val(r, parse_decimal!(binary_part(o, s, l), s), o, s + l, st, cfg)

  if Code.ensure_loaded?(Decimal) do
    defp make_decimal(sign, coef, exp), do: %Decimal{sign: sign, coef: coef, exp: exp}

    defp parse_decimal!(num_bin, pos) do
      Decimal.new(num_bin)
    rescue
      Decimal.Error -> throw({:unexpected_token, num_bin, pos})
    end
  else
    defp make_decimal(_sign, _coef, _exp), do: throw(:unexpected_end_of_buffer)
    defp parse_decimal!(num_bin, pos), do: throw({:unexpected_token, num_bin, pos})
  end

  defp skip_trailing_ws(<<ws, r::binary>>) when ws in [?\s, ?\n, ?\r, ?\t],
    do: skip_trailing_ws(r)

  defp skip_trailing_ws(rest), do: rest

  defp format_charlist_result({:error, {:unexpected_token, bin}}) when is_binary(bin),
    do: {:error, {:unexpected_token, to_charlist(bin)}}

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
