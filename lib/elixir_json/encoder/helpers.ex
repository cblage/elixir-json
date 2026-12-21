defmodule ElixirJSON.Encoder.Helpers do
  @moduledoc """
  Helper functions for ElixirJSON.Encoder
  """

  import Bitwise

  alias ElixirJSON.Encoder

  @check_pattern_key {__MODULE__, :check_pattern}
  @escape_pattern_key {__MODULE__, :escape_pattern}
  @escape_patterns Enum.map([?", ?\\ | Enum.to_list(0..31)], &<<&1>>)
  @check_patterns Enum.map([?", ?\\] ++ Enum.to_list(0..31) ++ Enum.to_list(128..255), &<<&1>>)

  # Borrow-free 56-bit SWAR constants and space-padding masks for 0..7-byte binaries.
  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @add60_7 0x60606060606060
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C
  @m_pad {0x20202020202020, 0x20202020202000, 0x20202020200000, 0x20202020000000,
          0x20202000000000, 0x20200000000000, 0x20000000000000, 0}

  @doc """
  Encodes an Elixir term into a JSON binary using direct built-in dispatch with
  `ElixirJSON.Encoder` protocol fallback for structs and other terms.
  """
  @spec encode(term) :: {:ok, binary} | {:error, term}
  def encode(term) do
    {:ok, :erlang.iolist_to_binary(encode_iodata(term, check_pattern()))}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  @doc """
  Encodes an Elixir term into a JSON binary, raising `ElixirJSON.Encoder.Error` on failure.
  """
  @spec encode!(term) :: binary
  def encode!(term) do
    :erlang.iolist_to_binary(encode_iodata(term, check_pattern()))
  catch
    :throw, {:elixir_json_encode_error, reason} ->
      raise ElixirJSON.Encoder.Error, error_info: reason
  end

  @doc """
  Encodes an Elixir term into JSON iodata using direct built-in dispatch with
  `ElixirJSON.Encoder` protocol fallback for structs and other terms.
  """
  @spec encode_to_iodata(term) :: {:ok, iodata} | {:error, term}
  def encode_to_iodata(term) do
    {:ok, encode_iodata(term, check_pattern())}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  @doc """
  Encodes an Elixir term into JSON iodata, raising `ElixirJSON.Encoder.Error` on failure.
  """
  @spec encode_to_iodata!(term) :: iodata
  def encode_to_iodata!(term) do
    encode_iodata(term, check_pattern())
  catch
    :throw, {:elixir_json_encode_error, reason} ->
      raise ElixirJSON.Encoder.Error, error_info: reason
  end

  @doc false
  @spec encode_string(binary) :: {:ok, binary} | {:error, term}
  def encode_string(""), do: {:ok, "\"\""}

  def encode_string(binary) when is_binary(binary) do
    {:ok, :erlang.iolist_to_binary([?", escape_inner(binary, check_pattern()), ?"])}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  @doc """
  Given an enumerable encode the enumerable as an array.
  """
  @spec enum_encode(Enumerable.t()) :: {:ok, binary} | {:error, term}
  def enum_encode([]), do: {:ok, "[]"}

  def enum_encode(list) when is_list(list) do
    {:ok, :erlang.iolist_to_binary(encode_array(list, check_pattern()))}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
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
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  def dict_encode([]), do: {:ok, "{}"}

  def dict_encode(list) when is_list(list) do
    {:ok, :erlang.iolist_to_binary(encode_pairs(list, check_pattern()))}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  def dict_encode(coll) do
    coll |> Enum.to_list() |> dict_encode()
  end

  defp check_pattern do
    case :persistent_term.get(@check_pattern_key, :undefined) do
      :undefined ->
        pat = :binary.compile_pattern(@check_patterns)
        :persistent_term.put(@check_pattern_key, pat)
        pat

      pat ->
        pat
    end
  end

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
    [?", escape_inner(binary, cc), ?"]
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

  defp encode_iodata(["" | tail], cc) do
    ["[\"\"" | encode_array_rest(tail, cc)]
  end

  defp encode_iodata([head | tail], cc) when is_binary(head) do
    ["[\"", escape_inner(head, cc), ?" | encode_array_rest(tail, cc)]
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
    throw({:elixir_json_encode_error, :invalid_bitstring})
  end

  defp encode_iodata(term, _cc) do
    case Encoder.encode(term) do
      {:ok, encoded} when is_binary(encoded) ->
        validate_custom_utf8!(encoded)

      {:error, reason} ->
        throw({:elixir_json_encode_error, reason})

      other ->
        throw({:elixir_json_encode_error, other})
    end
  end

  defp validate_custom_utf8!(encoded) do
    case :unicode.characters_to_binary(encoded) do
      ^encoded -> encoded
      _ -> throw({:elixir_json_encode_error, :invalid_utf8})
    end
  end

  defp keyword_list?([{key, _} | tail]) when is_atom(key), do: keyword_list?(tail)
  defp keyword_list?([]), do: true
  defp keyword_list?(_), do: false

  defp encode_array([head | tail], cc) do
    [?[, encode_iodata(head, cc) | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest([], _cc), do: [?]]

  defp encode_array_rest(["" | tail], cc) do
    [",\"\"" | encode_array_rest(tail, cc)]
  end

  defp encode_array_rest([head | tail], cc) when is_binary(head) do
    [",\"", escape_inner(head, cc), ?" | encode_array_rest(tail, cc)]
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
    encode_map_loop(:maps.next(:maps.iterator(map)), cc, [?}])
  end

  defp encode_map_loop({key, value, iter}, cc, acc) when is_binary(key) do
    key_io = escape_inner(key, cc)

    case :maps.next(iter) do
      :none -> encode_val_tail("{\"", key_io, value, acc, cc)
      next -> encode_map_loop(next, cc, encode_val_tail(",\"", key_io, value, acc, cc))
    end
  end

  defp encode_map_loop({key, value, iter}, cc, acc)
       when is_atom(key) and key not in [nil, true, false] do
    key_io = escape_inner(Atom.to_string(key), cc)

    case :maps.next(iter) do
      :none -> encode_val_tail("{\"", key_io, value, acc, cc)
      next -> encode_map_loop(next, cc, encode_val_tail(",\"", key_io, value, acc, cc))
    end
  end

  defp encode_map_loop({key, value, iter}, cc, acc) do
    k_io = encode_iodata(key, cc)
    v_io = encode_iodata(value, cc)

    case :maps.next(iter) do
      :none -> [?{, k_io, ?:, v_io | acc]
      next -> encode_map_loop(next, cc, [?,, k_io, ?:, v_io | acc])
    end
  end

  @compile {:inline, encode_pair_kv: 6, encode_val_tail: 5}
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
        case :binary.match(binary, cc) do
          :nomatch -> binary
          {pos, 1} -> escape_hit(binary, pos, cc)
        end
      end
    else
      case :binary.match(binary, cc) do
        :nomatch -> binary
        {pos, 1} -> escape_hit(binary, pos, cc)
      end
    end
  end

  defp escape_hit(binary, pos, cc) do
    byte = :binary.at(binary, pos)

    if byte >= 128 or byte_size(binary) - pos >= 64 do
      escape_bulk(binary, pos)
    else
      escape_ascii_hit(binary, pos, byte, cc)
    end
  end

  defp escape_bulk(binary, pos) do
    tail = if pos == 0, do: binary, else: binary_part(binary, pos, byte_size(binary) - pos)

    case :unicode.characters_to_binary(tail) do
      ^tail -> escape_bulk_matches(binary, tail, pos)
      _ -> throw({:elixir_json_encode_error, :invalid_utf8})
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

  defp build_escaped_rev(bin, [{pos, 1} | rest], next_end, acc) do
    esc = escape_byte(:binary.at(bin, pos))
    after_pos = pos + 1

    acc2 =
      if after_pos == next_end do
        [esc | acc]
      else
        [esc, binary_part(bin, after_pos, next_end - after_pos) | acc]
      end

    build_escaped_rev(bin, rest, pos, acc2)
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
