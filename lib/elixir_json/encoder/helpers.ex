defmodule ElixirJSON.Encoder.Helpers do
  @moduledoc """
  Helper functions for ElixirJSON.Encoder
  """

  import Bitwise

  alias ElixirJSON.Encoder

  @patterns_key {__MODULE__, :escape_patterns}
  @escape_patterns Enum.map([?", ?\\ | Enum.to_list(0..31)], &<<&1>>)
  @check_patterns Enum.map([?", ?\\] ++ Enum.to_list(0..31) ++ Enum.to_list(128..255), &<<&1>>)

  # Borrow-free SWAR masks for 1..7-byte binaries decoded via :binary.decode_unsigned/1.
  @m_high {0, 0x80, 0x8080, 0x808080, 0x80808080, 0x8080808080, 0x808080808080, 0x80808080808080}
  @m_low {0, 0x7F, 0x7F7F, 0x7F7F7F, 0x7F7F7F7F, 0x7F7F7F7F7F, 0x7F7F7F7F7F7F, 0x7F7F7F7F7F7F7F}
  @m_a60 {0, 0x60, 0x6060, 0x606060, 0x60606060, 0x6060606060, 0x606060606060, 0x60606060606060}
  @m_quot {0, 0x22, 0x2222, 0x222222, 0x22222222, 0x2222222222, 0x222222222222, 0x22222222222222}
  @m_bslh {0, 0x5C, 0x5C5C, 0x5C5C5C, 0x5C5C5C5C, 0x5C5C5C5C5C, 0x5C5C5C5C5C5C, 0x5C5C5C5C5C5C5C}

  @doc """
  Encodes an Elixir term into a JSON binary using direct built-in dispatch with
  `ElixirJSON.Encoder` protocol fallback for structs and other terms.
  """
  @spec encode(term) :: {:ok, binary} | {:error, term}
  def encode(term) do
    {cc, ce} = patterns()
    {:ok, :erlang.iolist_to_binary(encode_iodata(term, cc, ce))}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  @doc """
  Encodes an Elixir term into a JSON binary, raising `ElixirJSON.Encoder.Error` on failure.
  """
  @spec encode!(term) :: binary
  def encode!(term) do
    {cc, ce} = patterns()
    :erlang.iolist_to_binary(encode_iodata(term, cc, ce))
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
    {cc, ce} = patterns()
    {:ok, encode_iodata(term, cc, ce)}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  @doc """
  Encodes an Elixir term into JSON iodata, raising `ElixirJSON.Encoder.Error` on failure.
  """
  @spec encode_to_iodata!(term) :: iodata
  def encode_to_iodata!(term) do
    {cc, ce} = patterns()
    encode_iodata(term, cc, ce)
  catch
    :throw, {:elixir_json_encode_error, reason} ->
      raise ElixirJSON.Encoder.Error, error_info: reason
  end

  @doc false
  @spec encode_string(binary) :: {:ok, binary} | {:error, term}
  def encode_string(""), do: {:ok, "\"\""}

  def encode_string(binary) when is_binary(binary) do
    {cc, ce} = patterns()
    {:ok, :erlang.iolist_to_binary([?", escape_inner(binary, cc, ce), ?"])}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  @doc """
  Given an enumerable encode the enumerable as an array.
  """
  @spec enum_encode(Enumerable.t()) :: {:ok, binary} | {:error, term}
  def enum_encode([]), do: {:ok, "[]"}

  def enum_encode(list) when is_list(list) do
    {cc, ce} = patterns()
    {:ok, :erlang.iolist_to_binary(encode_array(list, cc, ce))}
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
  def dict_encode(map) when is_map(map) and not is_struct(map) do
    {cc, ce} = patterns()
    {:ok, :erlang.iolist_to_binary(encode_map(map, cc, ce))}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  def dict_encode([]), do: {:ok, "{}"}

  def dict_encode(list) when is_list(list) do
    {cc, ce} = patterns()
    {:ok, :erlang.iolist_to_binary(encode_pairs(list, cc, ce))}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  def dict_encode(coll) do
    coll |> Enum.to_list() |> dict_encode()
  end

  defp patterns do
    case :persistent_term.get(@patterns_key, :undefined) do
      :undefined ->
        pair =
          {:binary.compile_pattern(@check_patterns), :binary.compile_pattern(@escape_patterns)}

        :persistent_term.put(@patterns_key, pair)
        pair

      pair ->
        pair
    end
  end

  defp encode_iodata("", _cc, _ce), do: "\"\""

  defp encode_iodata(binary, cc, ce) when is_binary(binary) do
    [?", escape_inner(binary, cc, ce), ?"]
  end

  defp encode_iodata(number, _cc, _ce) when is_integer(number) do
    Integer.to_string(number)
  end

  defp encode_iodata(nil, _cc, _ce), do: "null"
  defp encode_iodata(true, _cc, _ce), do: "true"
  defp encode_iodata(false, _cc, _ce), do: "false"

  defp encode_iodata(number, _cc, _ce) when is_float(number) do
    :erlang.float_to_binary(number, [:short])
  end

  defp encode_iodata(map, cc, ce) when is_map(map) and not is_struct(map) do
    encode_map(map, cc, ce)
  end

  defp encode_iodata([], _cc, _ce), do: "[]"

  defp encode_iodata([{key, _} | _] = list, cc, ce) when is_atom(key) do
    if keyword_list?(list) do
      encode_pairs(list, cc, ce)
    else
      encode_array(list, cc, ce)
    end
  end

  defp encode_iodata([head | tail], cc, ce) do
    [?[, encode_iodata(head, cc, ce) | encode_array_rest(tail, cc, ce)]
  end

  defp encode_iodata(atom, cc, ce) when is_atom(atom) do
    [?", escape_inner(Atom.to_string(atom), cc, ce), ?"]
  end

  defp encode_iodata({}, _cc, _ce), do: "[]"

  defp encode_iodata(tuple, cc, ce) when is_tuple(tuple) do
    [
      ?[,
      encode_iodata(elem(tuple, 0), cc, ce)
      | encode_tuple_rest(tuple, 1, tuple_size(tuple), cc, ce)
    ]
  end

  defp encode_iodata(bitstring, _cc, _ce) when is_bitstring(bitstring) do
    throw({:elixir_json_encode_error, :invalid_bitstring})
  end

  defp encode_iodata(term, _cc, _ce) do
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

  defp encode_array([head | tail], cc, ce) do
    [?[, encode_iodata(head, cc, ce) | encode_array_rest(tail, cc, ce)]
  end

  defp encode_array_rest([], _cc, _ce), do: [?]]

  defp encode_array_rest(["" | tail], cc, ce) do
    [",\"\"" | encode_array_rest(tail, cc, ce)]
  end

  defp encode_array_rest([head | tail], cc, ce) when is_binary(head) do
    [",\"", escape_inner(head, cc, ce), ?" | encode_array_rest(tail, cc, ce)]
  end

  defp encode_array_rest([head | tail], cc, ce) when is_integer(head) do
    [?,, Integer.to_string(head) | encode_array_rest(tail, cc, ce)]
  end

  defp encode_array_rest([head | tail], cc, ce) when is_float(head) do
    [?,, :erlang.float_to_binary(head, [:short]) | encode_array_rest(tail, cc, ce)]
  end

  defp encode_array_rest([head | tail], cc, ce) do
    [?,, encode_iodata(head, cc, ce) | encode_array_rest(tail, cc, ce)]
  end

  defp encode_tuple_rest(_tuple, index, size, _cc, _ce) when index == size, do: [?]]

  defp encode_tuple_rest(tuple, index, size, cc, ce) do
    [
      ?,,
      encode_iodata(elem(tuple, index), cc, ce)
      | encode_tuple_rest(tuple, index + 1, size, cc, ce)
    ]
  end

  defp encode_pairs([{key, value} | tail], cc, ce) do
    encode_pair_kv("{\"", ?{, key, value, encode_pairs_rest(tail, cc, ce), cc, ce)
  end

  defp encode_pairs_rest([], _cc, _ce), do: [?}]

  defp encode_pairs_rest([{key, value} | tail], cc, ce) do
    encode_pair_kv(",\"", ?,, key, value, encode_pairs_rest(tail, cc, ce), cc, ce)
  end

  defp encode_map(map, cc, ce) do
    case :maps.next(:maps.iterator(map)) do
      :none ->
        "{}"

      {key, value, iter} ->
        encode_iter_kv("{\"", ?{, key, value, iter, cc, ce)
    end
  end

  defp encode_map_rest(:none, _cc, _ce), do: [?}]

  defp encode_map_rest({key, value, iter}, cc, ce) do
    encode_iter_kv(",\"", ?,, key, value, iter, cc, ce)
  end

  @compile {:inline, encode_iter_kv: 7, encode_pair_kv: 7, encode_val_tail: 6}
  defp encode_iter_kv(qopen, _open, key, value, iter, cc, ce) when is_binary(key) do
    key_io = escape_inner(key, cc, ce)
    tail = encode_map_rest(:maps.next(iter), cc, ce)
    encode_val_tail(qopen, key_io, value, tail, cc, ce)
  end

  defp encode_iter_kv(qopen, _open, key, value, iter, cc, ce)
       when is_atom(key) and key not in [nil, true, false] do
    key_io = escape_inner(Atom.to_string(key), cc, ce)
    tail = encode_map_rest(:maps.next(iter), cc, ce)
    encode_val_tail(qopen, key_io, value, tail, cc, ce)
  end

  defp encode_iter_kv(_qopen, open, key, value, iter, cc, ce) do
    [
      open,
      encode_iodata(key, cc, ce),
      ?:,
      encode_iodata(value, cc, ce) | encode_map_rest(:maps.next(iter), cc, ce)
    ]
  end

  defp encode_pair_kv(qopen, _open, key, value, tail, cc, ce) when is_binary(key) do
    encode_val_tail(qopen, escape_inner(key, cc, ce), value, tail, cc, ce)
  end

  defp encode_pair_kv(qopen, _open, key, value, tail, cc, ce)
       when is_atom(key) and key not in [nil, true, false] do
    encode_val_tail(qopen, escape_inner(Atom.to_string(key), cc, ce), value, tail, cc, ce)
  end

  defp encode_pair_kv(_qopen, open, key, value, tail, cc, ce) do
    [open, encode_iodata(key, cc, ce), ?:, encode_iodata(value, cc, ce) | tail]
  end

  defp encode_val_tail(open, key_io, "", tail, _cc, _ce) do
    [open, key_io, "\":\"\"" | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, cc, ce) when is_binary(value) do
    [open, key_io, "\":\"", escape_inner(value, cc, ce), ?" | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, _cc, _ce) when is_integer(value) do
    [open, key_io, "\":", Integer.to_string(value) | tail]
  end

  defp encode_val_tail(open, key_io, nil, tail, _cc, _ce) do
    [open, key_io, "\":null" | tail]
  end

  defp encode_val_tail(open, key_io, true, tail, _cc, _ce) do
    [open, key_io, "\":true" | tail]
  end

  defp encode_val_tail(open, key_io, false, tail, _cc, _ce) do
    [open, key_io, "\":false" | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, _cc, _ce) when is_float(value) do
    [open, key_io, "\":", :erlang.float_to_binary(value, [:short]) | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, cc, ce) do
    [open, key_io, "\":", encode_iodata(value, cc, ce) | tail]
  end

  @compile {:inline, escape_inner: 3}
  defp escape_inner("", _cc, _ce), do: ""

  defp escape_inner(binary, cc, ce) do
    sz = byte_size(binary)

    if sz <= 7 do
      w = :binary.decode_unsigned(binary)
      hi = elem(@m_high, sz)
      lo = elem(@m_low, sz)

      if (w &&& hi) == 0 and
           (w + elem(@m_a60, sz) &&& bxor(w, elem(@m_quot, sz)) + lo &&&
              bxor(w, elem(@m_bslh, sz)) + lo &&& hi) == hi do
        binary
      else
        escape_scan(binary, cc, ce)
      end
    else
      escape_scan(binary, cc, ce)
    end
  end

  defp escape_scan(binary, cc, ce) do
    case :binary.match(binary, cc) do
      :nomatch -> binary
      {pos, 1} -> escape_hit(binary, pos, cc, ce)
    end
  end

  defp escape_hit(binary, pos, cc, ce) do
    byte = :binary.at(binary, pos)

    if byte >= 128 do
      escape_utf8_hit(binary, pos, ce)
    else
      escape_ascii_hit(binary, pos, byte, cc, ce)
    end
  end

  defp escape_utf8_hit(binary, pos, ce) do
    <<_::binary-size(^pos), tail::binary>> = binary

    case :unicode.characters_to_binary(tail) do
      ^tail -> escape_utf8_tail(binary, tail, pos, ce)
      _ -> throw({:elixir_json_encode_error, :invalid_utf8})
    end
  end

  defp escape_utf8_tail(binary, tail, pos, ce) do
    case :binary.match(tail, ce) do
      :nomatch -> binary
      {esc_pos, 1} -> escape_rest(binary, pos + esc_pos, ce)
    end
  end

  defp escape_ascii_hit(<<_byte, rest::binary>>, 0, byte, cc, ce) do
    finish_escape_checked(escape_byte(byte), rest, cc, ce)
  end

  defp escape_ascii_hit(binary, pos, byte, cc, ce) do
    <<prefix::binary-size(^pos), _b, rest::binary>> = binary
    [prefix | finish_escape_checked(escape_byte(byte), rest, cc, ce)]
  end

  defp finish_escape_checked(esc, <<>>, _cc, _ce), do: [esc]

  defp finish_escape_checked(esc, rest, cc, ce) do
    case :binary.match(rest, cc) do
      :nomatch -> [esc, rest]
      {next_pos, 1} -> [esc | escape_hit(rest, next_pos, cc, ce)]
    end
  end

  defp escape_rest(<<byte, rest::binary>>, 0, ce) do
    finish_escape_rest(escape_byte(byte), rest, ce)
  end

  defp escape_rest(binary, pos, ce) do
    <<prefix::binary-size(^pos), byte, rest::binary>> = binary
    [prefix | finish_escape_rest(escape_byte(byte), rest, ce)]
  end

  defp finish_escape_rest(esc, <<>>, _ce), do: [esc]

  defp finish_escape_rest(esc, rest, ce) do
    case :binary.match(rest, ce) do
      :nomatch -> [esc, rest]
      {next_pos, 1} -> [esc | escape_rest(rest, next_pos, ce)]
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
