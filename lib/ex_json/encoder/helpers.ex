defmodule ExJSON.Encoder.Helpers do
  @moduledoc """
  Helper functions for ExJSON.Encoder
  """

  @dialyzer :no_improper_lists

  import Bitwise

  alias ExJSON.Encoder.Iodata

  @check_pattern_key {__MODULE__, :check_pattern}
  @escape_pattern_key {__MODULE__, :escape_pattern}
  @escape_patterns Enum.map([?", ?\\ | Enum.to_list(0..31)], &<<&1>>)
  @check_patterns Enum.map([?", ?\\] ++ Enum.to_list(0..31) ++ Enum.to_list(128..255), &<<&1>>)

  # Borrow-free 56-bit SWAR constants, space-padding masks, and 0..255 integer literal tables.
  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @add60_7 0x60606060606060
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C
  @sl_shift 29
  @sl_mask 0x1FFFFFFF
  @sl_limit 0x20000000
  @small_ints List.to_tuple(for i <- 0..255, do: Integer.to_string(i))
  @small_kv_ints List.to_tuple(for i <- 0..255, do: "\":#{i}")
  @small_kv_ints_c List.to_tuple(for i <- 0..255, do: "\":#{i},\"")
  @small_kv_ints_end List.to_tuple(for i <- 0..255, do: "\":#{i}}")
  @small_arr_ints List.to_tuple(for i <- 0..255, do: ",#{i}")
  @m_pad {0x20202020202020, 0x20202020202000, 0x20202020200000, 0x20202020000000,
          0x20202000000000, 0x20200000000000, 0x20000000000000, 0}

  @doc """
  Encodes an Elixir term into a JSON binary using direct built-in dispatch with
  `ExJSON.Encoder` protocol fallback for structs and other terms.
  """
  @spec encode(term) :: {:ok, binary} | {:error, term}
  def encode(term) do
    {:ok, :erlang.iolist_to_binary(encode_iodata(term, check_pattern()))}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
  end

  @doc """
  Encodes an Elixir term into a JSON binary, raising `ExJSON.Encoder.Error` on failure.
  """
  @spec encode!(term) :: binary
  def encode!(term) do
    :erlang.iolist_to_binary(encode_iodata(term, check_pattern()))
  catch
    :throw, {:ex_json_encode_error, reason} ->
      raise ExJSON.Encoder.Error, error_info: reason
  end

  @doc """
  Encodes an Elixir term into JSON iodata using direct built-in dispatch with
  `ExJSON.Encoder` protocol fallback for structs and other terms.
  """
  @spec encode_to_iodata(term) :: {:ok, iodata} | {:error, term}
  def encode_to_iodata(term) do
    {:ok, encode_iodata(term, check_pattern())}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
  end

  @doc """
  Encodes an Elixir term into JSON iodata, raising `ExJSON.Encoder.Error` on failure.
  """
  @spec encode_to_iodata!(term) :: iodata
  def encode_to_iodata!(term) do
    encode_iodata(term, check_pattern())
  catch
    :throw, {:ex_json_encode_error, reason} ->
      raise ExJSON.Encoder.Error, error_info: reason
  end

  @doc false
  @spec encode_string(binary) :: {:ok, binary} | {:error, term}
  def encode_string(""), do: {:ok, "\"\""}

  def encode_string(binary) when is_binary(binary) do
    {:ok, :erlang.iolist_to_binary([?", escape_inner(binary, check_pattern()) | "\""])}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
  end

  @doc """
  Given an enumerable encode the enumerable as an array.
  """
  @spec enum_encode(Enumerable.t()) :: {:ok, binary} | {:error, term}
  def enum_encode([]), do: {:ok, "[]"}

  def enum_encode(list) when is_list(list) do
    {:ok, :erlang.iolist_to_binary(encode_array(list, check_pattern()))}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
  end

  def enum_encode(coll) do
    coll |> Enum.to_list() |> enum_encode()
  end

  @doc """
  Given an enumerable that yields tuples of `{key, value}` encode the enumerable
  as an object.
  """
  @spec dict_encode(Enumerable.t()) :: {:ok, binary} | {:error, term}
  def dict_encode(map) when is_map(map) and not is_struct(map) and map_size(map) == 0 do
    {:ok, "{}"}
  end

  def dict_encode(map) when is_map(map) and not is_struct(map) do
    {:ok, :erlang.iolist_to_binary(encode_map(map, check_pattern()))}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
  end

  def dict_encode([]), do: {:ok, "{}"}

  def dict_encode(list) when is_list(list) do
    {:ok, :erlang.iolist_to_binary(encode_pairs(list, check_pattern()))}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
  end

  def dict_encode(coll) do
    coll |> Enum.to_list() |> dict_encode()
  end

  @doc false
  def check_pattern do
    case :persistent_term.get(@check_pattern_key, :undefined) do
      :undefined ->
        pat = :binary.compile_pattern(@check_patterns)
        :persistent_term.put(@check_pattern_key, pat)
        pat

      pat ->
        pat
    end
  end

  @doc false
  def encode_iodata_value(term, cc), do: encode_iodata(term, cc)

  @doc false
  def encode_iodata_default(term), do: encode_iodata(term, check_pattern())

  @doc false
  def encode_pairs_default(pairs), do: encode_pairs(pairs, check_pattern())

  @doc false
  def escape_inner_json(binary), do: escape_inner(binary, check_pattern())

  defp escape_pattern do
    case :persistent_term.get(@escape_pattern_key, :undefined) do
      :undefined ->
        pat = :binary.compile_pattern(@escape_patterns)
        :persistent_term.put(@escape_pattern_key, pat)
        pat

      pat ->
        pat
    end
  end

  defp encode_iodata("", _cc), do: "\"\""

  defp encode_iodata(binary, cc) when is_binary(binary) do
    [?", escape_inner(binary, cc) | "\""]
  end

  defp encode_iodata(number, _cc) when is_integer(number) and number >= 0 and number < 256 do
    elem(@small_ints, number)
  end

  defp encode_iodata(number, _cc) when is_integer(number) do
    Integer.to_string(number)
  end

  defp encode_iodata(nil, _cc), do: "null"
  defp encode_iodata(true, _cc), do: "true"
  defp encode_iodata(false, _cc), do: "false"

  defp encode_iodata(number, _cc) when is_float(number) do
    :erlang.float_to_binary(number, [:short])
  end

  defp encode_iodata(map, _cc) when is_map(map) and not is_struct(map) and map_size(map) == 0 do
    "{}"
  end

  defp encode_iodata(map, cc) when is_map(map) and not is_struct(map) do
    encode_map(map, cc)
  end

  defp encode_iodata([], _cc), do: "[]"

  defp encode_iodata([head | tail], cc)
       when is_map(head) and not is_struct(head) and map_size(head) == 0 do
    ["[{}" | encode_array_rest(tail, cc)]
  end

  defp encode_iodata([head | tail], cc) when is_map(head) and not is_struct(head) do
    [?[, encode_map(head, cc) | encode_array_rest(tail, cc)]
  end

  defp encode_iodata(["" | tail], cc) do
    ["[\"\"" | encode_array_rest(tail, cc)]
  end

  defp encode_iodata([head | tail], cc) when is_binary(head) do
    ["[\"", escape_inner(head, cc), ?" | encode_array_rest(tail, cc)]
  end

  defp encode_iodata([head | tail], cc) when is_integer(head) and head >= 0 and head < 256 do
    [?[, elem(@small_ints, head) | encode_array_rest(tail, cc)]
  end

  defp encode_iodata([head | tail], cc) when is_integer(head) do
    [?[, Integer.to_string(head) | encode_array_rest(tail, cc)]
  end

  defp encode_iodata([head | tail], cc) when is_float(head) do
    [?[, :erlang.float_to_binary(head, [:short]) | encode_array_rest(tail, cc)]
  end

  defp encode_iodata([{key, _} | _] = list, cc) when is_atom(key) do
    if keyword_list?(list) do
      encode_pairs(list, cc)
    else
      encode_array(list, cc)
    end
  end

  defp encode_iodata([head | tail], cc) do
    [?[, encode_iodata(head, cc) | encode_array_rest(tail, cc)]
  end

  defp encode_iodata(atom, cc) when is_atom(atom) do
    [?", escape_inner(Atom.to_string(atom), cc), ?"]
  end

  defp encode_iodata({}, _cc), do: "[]"

  defp encode_iodata(tuple, cc) when is_tuple(tuple) do
    [
      ?[,
      encode_iodata(elem(tuple, 0), cc)
      | encode_tuple_rest(tuple, 1, tuple_size(tuple), cc)
    ]
  end

  defp encode_iodata(bitstring, _cc) when is_bitstring(bitstring) do
    throw({:ex_json_encode_error, :invalid_bitstring})
  end

  defp encode_iodata(term, _cc) do
    Iodata.encode_iodata(term, :default)
  end

  @doc false
  def validate_custom_utf8!(encoded) do
    case :unicode.characters_to_binary(encoded) do
      ^encoded -> encoded
      _ -> throw({:ex_json_encode_error, :invalid_utf8})
    end
  end

  defp keyword_list?([{key, _} | tail]) when is_atom(key), do: keyword_list?(tail)
  defp keyword_list?([]), do: true
  defp keyword_list?(_), do: false

  defp encode_array([head | tail], cc) do
    [?[, encode_iodata(head, cc) | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest([], _cc), do: [?]]

  defp encode_array_rest([head | tail], cc)
       when is_map(head) and not is_struct(head) and map_size(head) == 0 do
    [",{}" | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest([head | tail], cc) when is_map(head) and not is_struct(head) do
    [?,, encode_map(head, cc) | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest(["" | tail], cc) do
    [",\"\"" | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest([head | tail], cc) when is_binary(head) do
    [",\"", escape_inner(head, cc), ?" | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest([head | tail], cc) when is_integer(head) and head >= 0 and head < 256 do
    [elem(@small_arr_ints, head) | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest([head | tail], cc) when is_integer(head) do
    [?,, Integer.to_string(head) | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest([head | tail], cc) when is_float(head) do
    [?,, :erlang.float_to_binary(head, [:short]) | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest([nil | tail], cc) do
    [",null" | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest([true | tail], cc) do
    [",true" | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest([false | tail], cc) do
    [",false" | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest([head | tail], cc) do
    [?,, encode_iodata(head, cc) | encode_array_rest(tail, cc)]
  end

  defp encode_tuple_rest(_tuple, index, size, _cc) when index == size, do: [?]]

  defp encode_tuple_rest(tuple, index, size, cc) do
    [
      ?,,
      encode_iodata(elem(tuple, index), cc)
      | encode_tuple_rest(tuple, index + 1, size, cc)
    ]
  end

  defp encode_pairs([{key, value} | tail], cc) do
    encode_pair_kv("{\"", ?{, key, value, encode_pairs_rest(tail, cc), cc)
  end

  defp encode_pairs_rest([], _cc), do: [?}]

  defp encode_pairs_rest([{key, value} | tail], cc) do
    encode_pair_kv(",\"", ?,, key, value, encode_pairs_rest(tail, cc), cc)
  end

  defp encode_map(map, cc) do
    case :maps.next(:maps.iterator(map)) do
      {key, value, iter} when is_binary(key) ->
        acc = encode_val_close(escape_inner(key, cc), value, cc)

        case :maps.next(iter) do
          :none -> ["{\"" | acc]
          next -> encode_map_str_loop(next, cc, acc)
        end

      {key, value, iter} when is_atom(key) and key not in [nil, true, false] ->
        acc = encode_val_close(escape_inner(Atom.to_string(key), cc), value, cc)

        case :maps.next(iter) do
          :none -> ["{\"" | acc]
          next -> encode_map_str_loop(next, cc, acc)
        end

      other ->
        encode_map_loop(other, cc, [?}])
    end
  end

  defp encode_map_str_loop({key, value, iter}, cc, acc) when is_binary(key) do
    acc2 = encode_val_comma(escape_inner(key, cc), value, acc, cc)

    case :maps.next(iter) do
      :none -> ["{\"" | acc2]
      next -> encode_map_str_loop(next, cc, acc2)
    end
  end

  defp encode_map_str_loop({key, value, iter}, cc, acc)
       when is_atom(key) and key not in [nil, true, false] do
    acc2 = encode_val_comma(escape_inner(Atom.to_string(key), cc), value, acc, cc)

    case :maps.next(iter) do
      :none -> ["{\"" | acc2]
      next -> encode_map_str_loop(next, cc, acc2)
    end
  end

  defp encode_map_str_loop(other, cc, acc) do
    encode_map_loop(other, cc, [",\"" | acc])
  end

  defp encode_map_loop({key, value, iter}, cc, acc) do
    k_io = encode_fallback_key(key, cc)
    v_io = encode_iodata(value, cc)

    case :maps.next(iter) do
      :none -> [?{, k_io, ?:, v_io | acc]
      next -> encode_map_loop(next, cc, [?,, k_io, ?:, v_io | acc])
    end
  end

  defp encode_fallback_key(key, cc) when is_binary(key), do: [?", escape_inner(key, cc) | "\""]

  defp encode_fallback_key(key, cc) when is_atom(key) and key not in [nil, true, false] do
    [?", escape_inner(Atom.to_string(key), cc) | "\""]
  end

  defp encode_fallback_key(key, cc), do: encode_iodata(key, cc)

  @compile {:inline,
            encode_val_close: 3, encode_val_comma: 4, encode_pair_kv: 6, encode_val_tail: 5}
  defp encode_val_close(key_io, "", _cc), do: [key_io | "\":\"\"}"]

  defp encode_val_close(key_io, value, cc) when is_binary(value) do
    [key_io, "\":\"", escape_inner(value, cc) | "\"}"]
  end

  defp encode_val_close(key_io, value, _cc)
       when is_integer(value) and value >= 0 and value < 256 do
    [key_io | elem(@small_kv_ints_end, value)]
  end

  defp encode_val_close(key_io, value, _cc) when is_integer(value) do
    [key_io, "\":", Integer.to_string(value) | "}"]
  end

  defp encode_val_close(key_io, nil, _cc), do: [key_io | "\":null}"]
  defp encode_val_close(key_io, true, _cc), do: [key_io | "\":true}"]
  defp encode_val_close(key_io, false, _cc), do: [key_io | "\":false}"]

  defp encode_val_close(key_io, value, _cc) when is_float(value) do
    [key_io, "\":", :erlang.float_to_binary(value, [:short]) | "}"]
  end

  defp encode_val_close(key_io, value, cc) do
    [key_io, "\":", encode_iodata(value, cc) | "}"]
  end

  defp encode_val_comma(key_io, "", acc, _cc), do: [key_io, ~S/":"","/ | acc]

  defp encode_val_comma(key_io, value, acc, cc) when is_binary(value) do
    [key_io, "\":\"", escape_inner(value, cc), "\",\"" | acc]
  end

  defp encode_val_comma(key_io, value, acc, _cc)
       when is_integer(value) and value >= 0 and value < 256 do
    [key_io, elem(@small_kv_ints_c, value) | acc]
  end

  defp encode_val_comma(key_io, value, acc, _cc) when is_integer(value) do
    [key_io, "\":", Integer.to_string(value), ",\"" | acc]
  end

  defp encode_val_comma(key_io, nil, acc, _cc), do: [key_io, "\":null,\"" | acc]
  defp encode_val_comma(key_io, true, acc, _cc), do: [key_io, "\":true,\"" | acc]
  defp encode_val_comma(key_io, false, acc, _cc), do: [key_io, "\":false,\"" | acc]

  defp encode_val_comma(key_io, value, acc, _cc) when is_float(value) do
    [key_io, "\":", :erlang.float_to_binary(value, [:short]), ",\"" | acc]
  end

  defp encode_val_comma(key_io, value, acc, cc) do
    [key_io, "\":", encode_iodata(value, cc), ",\"" | acc]
  end

  defp encode_pair_kv(qopen, _open, key, value, tail, cc) when is_binary(key) do
    encode_val_tail(qopen, escape_inner(key, cc), value, tail, cc)
  end

  defp encode_pair_kv(qopen, _open, key, value, tail, cc)
       when is_atom(key) and key not in [nil, true, false] do
    encode_val_tail(qopen, escape_inner(Atom.to_string(key), cc), value, tail, cc)
  end

  defp encode_pair_kv(_qopen, open, key, value, tail, cc) do
    [open, encode_iodata(key, cc), ?:, encode_iodata(value, cc) | tail]
  end

  defp encode_val_tail(open, key_io, "", tail, _cc) do
    [open, key_io, "\":\"\"" | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, cc) when is_binary(value) do
    [open, key_io, "\":\"", escape_inner(value, cc), ?" | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, _cc)
       when is_integer(value) and value >= 0 and value < 256 do
    [open, key_io, elem(@small_kv_ints, value) | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, _cc) when is_integer(value) do
    [open, key_io, "\":", Integer.to_string(value) | tail]
  end

  defp encode_val_tail(open, key_io, nil, tail, _cc) do
    [open, key_io, "\":null" | tail]
  end

  defp encode_val_tail(open, key_io, true, tail, _cc) do
    [open, key_io, "\":true" | tail]
  end

  defp encode_val_tail(open, key_io, false, tail, _cc) do
    [open, key_io, "\":false" | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, _cc) when is_float(value) do
    [open, key_io, "\":", :erlang.float_to_binary(value, [:short]) | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, cc) do
    [open, key_io, "\":", encode_iodata(value, cc) | tail]
  end

  @compile {:inline, escape_inner: 2}
  defp escape_inner(binary, cc) do
    sz = byte_size(binary)

    if sz <= 7 do
      w = :binary.decode_unsigned(binary) ||| elem(@m_pad, sz)

      if (w &&& @high7) == 0 and
           (w + @add60_7 &&& bxor(w, @quot7) + @low7 &&& bxor(w, @bslh7) + @low7 &&& @high7) ==
             @high7 do
        binary
      else
        escape_long(binary, sz, cc)
      end
    else
      escape_long(binary, sz, cc)
    end
  end

  # Strings >= 28 bytes bypass the 162-pattern :binary.match/2 scan via register-pinned 2-arg SWAR;
  # 8..27-byte strings keep zero-allocation :binary.match/2 so short-string payloads avoid match-state churn.
  defp escape_long(binary, sz, cc) when sz >= 28 do
    case scan_ascii28(binary, 0) do
      :ok -> binary
      pos -> escape_hit(binary, pos, cc)
    end
  end

  defp escape_long(binary, _sz, cc) do
    case :binary.match(binary, cc) do
      :nomatch -> binary
      {pos, 1} -> escape_hit(binary, pos, cc)
    end
  end

  defp scan_ascii28(<<w1::56, w2::56, w3::56, w4::56, rest::binary>>, pos) do
    if ((w1 ||| w2 ||| w3 ||| w4) &&& @high7) == 0 and
         (swar_ascii_mask7(w1) &&& swar_ascii_mask7(w2) &&&
            swar_ascii_mask7(w3) &&& swar_ascii_mask7(w4) &&& @high7) == @high7 do
      scan_ascii28(rest, pos + 28)
    else
      bad_pos28(w1, w2, w3, w4, pos)
    end
  end

  defp scan_ascii28(bin, pos), do: scan_ascii14_once(bin, pos)

  defp scan_ascii14_once(<<w1::56, w2::56, rest::binary>>, pos) do
    if ((w1 ||| w2) &&& @high7) == 0 and
         (swar_ascii_mask7(w1) &&& swar_ascii_mask7(w2) &&& @high7) == @high7 do
      scan_ascii7_once(rest, pos + 14)
    else
      bad_pos14(w1, w2, pos)
    end
  end

  defp scan_ascii14_once(bin, pos), do: scan_ascii7_once(bin, pos)

  defp scan_ascii7_once(<<w::56, rest::binary>>, pos) do
    if safe_ascii7?(w) do
      scan_ascii_tail(rest, pos + 7)
    else
      bad_pos7(w, pos, 48)
    end
  end

  defp scan_ascii7_once(bin, pos), do: scan_ascii_tail(bin, pos)

  defp scan_ascii_tail(<<c, rest::binary>>, pos)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_ascii_tail(rest, pos + 1)

  defp scan_ascii_tail(<<>>, _pos), do: :ok
  defp scan_ascii_tail(_, pos), do: pos

  defp bad_pos28(w1, w2, w3, w4, pos) do
    cond do
      not safe_ascii7?(w1) -> bad_pos7(w1, pos, 48)
      not safe_ascii7?(w2) -> bad_pos7(w2, pos + 7, 48)
      not safe_ascii7?(w3) -> bad_pos7(w3, pos + 14, 48)
      true -> bad_pos7(w4, pos + 21, 48)
    end
  end

  defp bad_pos14(w1, w2, pos) do
    if safe_ascii7?(w1), do: bad_pos7(w2, pos + 7, 48), else: bad_pos7(w1, pos, 48)
  end

  defp bad_pos7(w, pos, shift) do
    b = w >>> shift &&& 0xFF

    if b < 0x20 or b >= 0x80 or b == ?" or b == ?\\ do
      pos
    else
      bad_pos7(w, pos + 1, shift - 8)
    end
  end

  defp escape_hit(binary, pos, cc) do
    byte = :binary.at(binary, pos)

    cond do
      byte >= 128 or byte_size(binary) >= @sl_limit ->
        escape_bulk(binary, pos)

      byte_size(binary) - pos >= 64 ->
        <<_::binary-size(^pos), rest::binary>> = binary
        escape_swar_tail(rest, binary, 0, pos)

      true ->
        escape_ascii_hit(binary, pos, byte, cc)
    end
  end

  # Single-pass SWAR escaping for large ASCII-escape tails (< 512 MiB); packs {start, len} into
  # one fixnum so the 3-argument inner loops keep match-context reuse and SWAR words in X registers.
  defp escape_swar_28(<<w1::56, w2::56, w3::56, w4::56, rest::binary>> = bin, orig, sl) do
    if ((w1 ||| w2 ||| w3 ||| w4) &&& @high7) == 0 and
         (swar_ascii_mask7(w1) &&& swar_ascii_mask7(w2) &&&
            swar_ascii_mask7(w3) &&& swar_ascii_mask7(w4) &&& @high7) == @high7 do
      escape_swar_28(rest, orig, sl + 28)
    else
      escape_swar_14(bin, orig, sl)
    end
  end

  defp escape_swar_28(bin, orig, sl), do: escape_swar_14(bin, orig, sl)

  defp escape_swar_14(<<w1::56, w2::56, rest::binary>> = bin, orig, sl) do
    if ((w1 ||| w2) &&& @high7) == 0 and
         (swar_ascii_mask7(w1) &&& swar_ascii_mask7(w2) &&& @high7) == @high7 do
      escape_swar_7(rest, orig, sl >>> @sl_shift, (sl &&& @sl_mask) + 14)
    else
      escape_swar_7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask)
    end
  end

  defp escape_swar_14(bin, orig, sl),
    do: escape_swar_7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask)

  defp escape_swar_7(<<w::56, rest::binary>> = bin, orig, start, len) do
    if (w &&& @high7) == 0 and (swar_ascii_mask7(w) &&& @high7) == @high7 do
      escape_swar_7(rest, orig, start, len + 7)
    else
      escape_swar_tail(bin, orig, start, len)
    end
  end

  defp escape_swar_7(bin, orig, start, len), do: escape_swar_tail(bin, orig, start, len)

  defp escape_swar_tail(<<c, rest::binary>>, orig, start, len)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: escape_swar_tail(rest, orig, start, len + 1)

  defp escape_swar_tail(<<?\n, ?\n, rest::binary>>, orig, start, len) do
    if len == 0 do
      ["\\n\\n" | escape_swar_28(rest, orig, (start + 2) <<< @sl_shift)]
    else
      [
        slice_io(orig, start, len),
        "\\n\\n"
        | escape_swar_28(rest, orig, (start + len + 2) <<< @sl_shift)
      ]
    end
  end

  defp escape_swar_tail(<<?\n, rest::binary>>, orig, start, len) do
    if len == 0 do
      ["\\n" | escape_swar_28(rest, orig, (start + 1) <<< @sl_shift)]
    else
      [
        slice_io(orig, start, len),
        "\\n"
        | escape_swar_28(rest, orig, (start + len + 1) <<< @sl_shift)
      ]
    end
  end

  defp escape_swar_tail(<<?", rest::binary>>, orig, start, len) do
    if len == 0 do
      ["\\\"" | escape_swar_28(rest, orig, (start + 1) <<< @sl_shift)]
    else
      [
        slice_io(orig, start, len),
        "\\\""
        | escape_swar_28(rest, orig, (start + len + 1) <<< @sl_shift)
      ]
    end
  end

  defp escape_swar_tail(<<?\\, rest::binary>>, orig, start, len) do
    if len == 0 do
      ["\\\\" | escape_swar_28(rest, orig, (start + 1) <<< @sl_shift)]
    else
      [
        slice_io(orig, start, len),
        "\\\\"
        | escape_swar_28(rest, orig, (start + len + 1) <<< @sl_shift)
      ]
    end
  end

  defp escape_swar_tail(<<c, rest::binary>>, orig, start, len) when c < 0x80 do
    esc = escape_byte(c)

    if len == 0 do
      [esc | escape_swar_28(rest, orig, (start + 1) <<< @sl_shift)]
    else
      [
        slice_io(orig, start, len),
        esc
        | escape_swar_28(rest, orig, (start + len + 1) <<< @sl_shift)
      ]
    end
  end

  defp escape_swar_tail(<<>>, orig, start, len) do
    if len == 0, do: [], else: binary_part(orig, start, len)
  end

  defp escape_swar_tail(bin, orig, start, len) do
    pos = start + len
    check = if pos < 256, do: orig, else: binary_part(orig, pos, byte_size(orig) - pos)

    case :unicode.characters_to_binary(check) do
      ^check ->
        escape_utf8_28(bin, orig, start <<< @sl_shift ||| len)

      _ ->
        throw({:ex_json_encode_error, :invalid_utf8})
    end
  end

  # Single-pass SWAR escaping for validated UTF-8 strings (< 512 MiB); emits non-ASCII bytes
  # verbatim and avoids :binary.matches/2 tuple-list and :lists.reverse/2 overhead.
  defp escape_utf8_start(<<rest::binary>>, orig, sl), do: escape_utf8_28(rest, orig, sl)

  defp escape_utf8_28(<<w1::56, w2::56, w3::56, w4::56, rest::binary>> = bin, orig, sl) do
    if (swar_utf8_safe7(w1) &&& swar_utf8_safe7(w2) &&&
          swar_utf8_safe7(w3) &&& swar_utf8_safe7(w4)) == @high7 do
      escape_utf8_28(rest, orig, sl + 28)
    else
      escape_utf8_14(bin, orig, sl)
    end
  end

  defp escape_utf8_28(bin, orig, sl), do: escape_utf8_14(bin, orig, sl)

  defp escape_utf8_14(<<w1::56, w2::56, rest::binary>> = bin, orig, sl) do
    if (swar_utf8_safe7(w1) &&& swar_utf8_safe7(w2)) == @high7 do
      escape_utf8_7(rest, orig, sl >>> @sl_shift, (sl &&& @sl_mask) + 14)
    else
      escape_utf8_7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask)
    end
  end

  defp escape_utf8_14(bin, orig, sl),
    do: escape_utf8_7(bin, orig, sl >>> @sl_shift, sl &&& @sl_mask)

  defp escape_utf8_7(<<w::56, rest::binary>> = bin, orig, start, len) do
    if swar_utf8_safe7(w) == @high7 do
      escape_utf8_7(rest, orig, start, len + 7)
    else
      escape_utf8_tail(bin, orig, start, len)
    end
  end

  defp escape_utf8_7(bin, orig, start, len), do: escape_utf8_tail(bin, orig, start, len)

  defp escape_utf8_tail(<<c, rest::binary>>, orig, start, len)
       when c >= 0x20 and c != ?" and c != ?\\,
       do: escape_utf8_tail(rest, orig, start, len + 1)

  defp escape_utf8_tail(<<?\n, ?\n, rest::binary>>, orig, start, len) do
    if len == 0 do
      ["\\n\\n" | escape_utf8_28(rest, orig, (start + 2) <<< @sl_shift)]
    else
      [
        slice_io(orig, start, len),
        "\\n\\n"
        | escape_utf8_28(rest, orig, (start + len + 2) <<< @sl_shift)
      ]
    end
  end

  defp escape_utf8_tail(<<?\n, rest::binary>>, orig, start, len) do
    if len == 0 do
      ["\\n" | escape_utf8_28(rest, orig, (start + 1) <<< @sl_shift)]
    else
      [
        slice_io(orig, start, len),
        "\\n"
        | escape_utf8_28(rest, orig, (start + len + 1) <<< @sl_shift)
      ]
    end
  end

  defp escape_utf8_tail(<<?", rest::binary>>, orig, start, len) do
    if len == 0 do
      ["\\\"" | escape_utf8_28(rest, orig, (start + 1) <<< @sl_shift)]
    else
      [
        slice_io(orig, start, len),
        "\\\""
        | escape_utf8_28(rest, orig, (start + len + 1) <<< @sl_shift)
      ]
    end
  end

  defp escape_utf8_tail(<<?\\, rest::binary>>, orig, start, len) do
    if len == 0 do
      ["\\\\" | escape_utf8_28(rest, orig, (start + 1) <<< @sl_shift)]
    else
      [
        slice_io(orig, start, len),
        "\\\\"
        | escape_utf8_28(rest, orig, (start + len + 1) <<< @sl_shift)
      ]
    end
  end

  defp escape_utf8_tail(<<c, rest::binary>>, orig, start, len) do
    esc = escape_byte(c)

    if len == 0 do
      [esc | escape_utf8_28(rest, orig, (start + 1) <<< @sl_shift)]
    else
      [
        slice_io(orig, start, len),
        esc
        | escape_utf8_28(rest, orig, (start + len + 1) <<< @sl_shift)
      ]
    end
  end

  defp escape_utf8_tail(<<>>, orig, 0, _len), do: orig

  defp escape_utf8_tail(<<>>, orig, start, len) do
    if len == 0, do: [], else: binary_part(orig, start, len)
  end

  @compile {:inline, slice_io: 3, safe_ascii7?: 1, swar_ascii_mask7: 1, swar_utf8_safe7: 1}
  defp slice_io(orig, start, 1), do: :binary.at(orig, start)
  defp slice_io(orig, start, len), do: binary_part(orig, start, len)

  defp safe_ascii7?(w) do
    (w &&& @high7) == 0 and (swar_ascii_mask7(w) &&& @high7) == @high7
  end

  defp swar_ascii_mask7(w) do
    w + @add60_7 &&& bxor(w, @quot7) + @low7 &&& bxor(w, @bslh7) + @low7
  end

  defp swar_utf8_safe7(w) do
    w_low = w &&& @low7

    ((w_low + @add60_7 &&& bxor(w_low, @quot7) + @low7 &&& bxor(w_low, @bslh7) + @low7) ||| w) &&&
      @high7
  end

  defp escape_bulk(binary, pos) do
    tail = if pos == 0, do: binary, else: binary_part(binary, pos, byte_size(binary) - pos)

    case :unicode.characters_to_binary(tail) do
      ^tail ->
        if byte_size(binary) < @sl_limit do
          escape_utf8_start(tail, binary, pos)
        else
          escape_bulk_matches(binary, tail, pos)
        end

      _ ->
        throw({:ex_json_encode_error, :invalid_utf8})
    end
  end

  defp escape_bulk_matches(binary, tail, pos) do
    case :binary.matches(tail, escape_pattern()) do
      [] ->
        binary

      matches ->
        io = build_escaped_rev(tail, :lists.reverse(matches), byte_size(tail), [])
        if pos == 0, do: io, else: [binary_part(binary, 0, pos) | io]
    end
  end

  defp build_escaped_rev(bin, [], next_end, acc) do
    if next_end == 0, do: acc, else: [binary_part(bin, 0, next_end) | acc]
  end

  defp build_escaped_rev(bin, [{p2, 1}, {p1, 1} | rest] = list, next_end, acc)
       when p1 + 1 == p2 do
    b2 = :binary.at(bin, p2)

    if b2 == ?\n and :binary.at(bin, p1) == ?\n do
      build_escaped_rev(bin, rest, p1, prepend_esc(bin, "\\n\\n", p2 + 1, next_end, acc))
    else
      build_escaped_rev(
        bin,
        tl(list),
        p2,
        prepend_esc(bin, escape_byte(b2), p2 + 1, next_end, acc)
      )
    end
  end

  defp build_escaped_rev(bin, [{pos, 1} | rest], next_end, acc) do
    esc = escape_byte(:binary.at(bin, pos))
    build_escaped_rev(bin, rest, pos, prepend_esc(bin, esc, pos + 1, next_end, acc))
  end

  @compile {:inline, prepend_esc: 5, escape_byte: 1}
  defp prepend_esc(_bin, esc, after_pos, next_end, acc) when after_pos == next_end do
    [esc | acc]
  end

  defp prepend_esc(bin, esc, after_pos, next_end, acc) do
    [esc, binary_part(bin, after_pos, next_end - after_pos) | acc]
  end

  defp escape_ascii_hit(<<_byte, rest::binary>>, 0, byte, cc) do
    finish_escape_checked(escape_byte(byte), rest, cc)
  end

  defp escape_ascii_hit(binary, pos, byte, cc) do
    <<prefix::binary-size(^pos), _b, rest::binary>> = binary
    [prefix | finish_escape_checked(escape_byte(byte), rest, cc)]
  end

  defp finish_escape_checked(esc, <<>>, _cc), do: [esc]

  defp finish_escape_checked(esc, rest, cc) do
    case :binary.match(rest, cc) do
      :nomatch -> [esc, rest]
      {next_pos, 1} -> [esc | escape_hit(rest, next_pos, cc)]
    end
  end

  defp escape_byte(?"), do: "\\\""
  defp escape_byte(?\\), do: "\\\\"
  defp escape_byte(?\b), do: "\\b"
  defp escape_byte(?\f), do: "\\f"
  defp escape_byte(?\n), do: "\\n"
  defp escape_byte(?\r), do: "\\r"
  defp escape_byte(?\t), do: "\\t"

  for code <- 0..31, code not in [?\b, ?\f, ?\n, ?\r, ?\t] do
    hex = "\\u" <> String.pad_leading(Integer.to_string(code, 16), 4, "0")
    defp escape_byte(unquote(code)), do: unquote(hex)
  end
end
