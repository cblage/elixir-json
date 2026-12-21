defmodule ElixirJSON.Encoder.Helpers do
  @moduledoc """
  Helper functions for ElixirJSON.Encoder
  """

  alias ElixirJSON.Encoder

  @escape_pattern_key {__MODULE__, :escape_pattern}
  @escape_patterns Enum.map([?", ?\\ | Enum.to_list(0..31)], &<<&1>>)

  @doc """
  Encodes an Elixir term into a JSON binary using direct built-in dispatch with
  `ElixirJSON.Encoder` protocol fallback for structs and other terms.
  """
  @spec encode(term) :: {:ok, binary} | {:error, term}
  def encode(term) do
    cp = escape_pattern()
    finalize(encode_iodata(term, cp))
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  @doc """
  Encodes an Elixir term into a JSON binary, raising `ElixirJSON.Encoder.Error` on failure.
  """
  @spec encode!(term) :: binary
  def encode!(term) do
    cp = escape_pattern()
    finalize!(encode_iodata(term, cp))
  catch
    :throw, {:elixir_json_encode_error, reason} ->
      raise ElixirJSON.Encoder.Error, error_info: reason
  end

  @doc false
  @spec encode_string(binary) :: {:ok, binary} | {:error, term}
  def encode_string(""), do: {:ok, "\"\""}

  def encode_string(binary) when is_binary(binary) do
    cp = escape_pattern()
    finalize([?", escape_inner(binary, cp), ?"])
  end

  @doc """
  Given an enumerable encode the enumerable as an array.
  """
  @spec enum_encode(Enumerable.t()) :: {:ok, binary} | {:error, term}
  def enum_encode([]), do: {:ok, "[]"}

  def enum_encode(list) when is_list(list) do
    cp = escape_pattern()
    finalize(encode_array(list, cp))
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
    cp = escape_pattern()
    finalize(encode_map(map, cp))
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  def dict_encode([]), do: {:ok, "{}"}

  def dict_encode(list) when is_list(list) do
    cp = escape_pattern()
    finalize(encode_pairs(list, cp))
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  def dict_encode(coll) do
    coll |> Enum.to_list() |> dict_encode()
  end

  defp escape_pattern do
    case :persistent_term.get(@escape_pattern_key, :undefined) do
      :undefined ->
        cp = :binary.compile_pattern(@escape_patterns)
        :persistent_term.put(@escape_pattern_key, cp)
        cp

      cp ->
        cp
    end
  end

  defp finalize(iodata) do
    bin = :erlang.iolist_to_binary(iodata)

    case :unicode.characters_to_binary(bin) do
      ^bin -> {:ok, bin}
      _ -> {:error, :invalid_utf8}
    end
  end

  defp finalize!(iodata) do
    bin = :erlang.iolist_to_binary(iodata)

    case :unicode.characters_to_binary(bin) do
      ^bin -> bin
      _ -> raise ElixirJSON.Encoder.Error, error_info: :invalid_utf8
    end
  end

  defp encode_iodata("", _cp), do: "\"\""

  defp encode_iodata(binary, cp) when is_binary(binary) do
    [?", escape_inner(binary, cp), ?"]
  end

  defp encode_iodata(number, _cp) when is_integer(number) do
    Integer.to_string(number)
  end

  defp encode_iodata(nil, _cp), do: "null"
  defp encode_iodata(true, _cp), do: "true"
  defp encode_iodata(false, _cp), do: "false"

  defp encode_iodata(number, _cp) when is_float(number) do
    :erlang.float_to_binary(number, [:short])
  end

  defp encode_iodata(map, cp) when is_map(map) and not is_struct(map) do
    encode_map(map, cp)
  end

  defp encode_iodata([], _cp), do: "[]"

  defp encode_iodata([{key, _} | _] = list, cp) when is_atom(key) do
    if keyword_list?(list) do
      encode_pairs(list, cp)
    else
      encode_array(list, cp)
    end
  end

  defp encode_iodata([head | tail], cp) do
    [?[, encode_iodata(head, cp) | encode_array_rest(tail, cp)]
  end

  defp encode_iodata(atom, cp) when is_atom(atom) do
    [?", escape_inner(Atom.to_string(atom), cp), ?"]
  end

  defp encode_iodata({}, _cp), do: "[]"

  defp encode_iodata(tuple, cp) when is_tuple(tuple) do
    [?[, encode_iodata(elem(tuple, 0), cp) | encode_tuple_rest(tuple, 1, tuple_size(tuple), cp)]
  end

  defp encode_iodata(bitstring, _cp) when is_bitstring(bitstring) do
    throw({:elixir_json_encode_error, :invalid_bitstring})
  end

  defp encode_iodata(term, _cp) do
    case Encoder.encode(term) do
      {:ok, encoded} when is_binary(encoded) -> encoded
      {:error, reason} -> throw({:elixir_json_encode_error, reason})
      other -> throw({:elixir_json_encode_error, other})
    end
  end

  defp keyword_list?([{key, _} | tail]) when is_atom(key), do: keyword_list?(tail)
  defp keyword_list?([]), do: true
  defp keyword_list?(_), do: false

  defp encode_array([head | tail], cp) do
    [?[, encode_iodata(head, cp) | encode_array_rest(tail, cp)]
  end

  defp encode_array_rest([], _cp), do: [?]]

  defp encode_array_rest(["" | tail], cp) do
    [",\"\"" | encode_array_rest(tail, cp)]
  end

  defp encode_array_rest([head | tail], cp) when is_binary(head) do
    [",\"", escape_inner(head, cp), ?" | encode_array_rest(tail, cp)]
  end

  defp encode_array_rest([head | tail], cp) when is_integer(head) do
    [?,, Integer.to_string(head) | encode_array_rest(tail, cp)]
  end

  defp encode_array_rest([head | tail], cp) when is_float(head) do
    [?,, :erlang.float_to_binary(head, [:short]) | encode_array_rest(tail, cp)]
  end

  defp encode_array_rest([head | tail], cp) do
    [?,, encode_iodata(head, cp) | encode_array_rest(tail, cp)]
  end

  defp encode_tuple_rest(_tuple, index, size, _cp) when index == size, do: [?]]

  defp encode_tuple_rest(tuple, index, size, cp) do
    [?,, encode_iodata(elem(tuple, index), cp) | encode_tuple_rest(tuple, index + 1, size, cp)]
  end

  defp encode_pairs([{key, value} | tail], cp) do
    encode_pair_kv("{\"", ?{, key, value, encode_pairs_rest(tail, cp), cp)
  end

  defp encode_pairs_rest([], _cp), do: [?}]

  defp encode_pairs_rest([{key, value} | tail], cp) do
    encode_pair_kv(",\"", ?,, key, value, encode_pairs_rest(tail, cp), cp)
  end

  defp encode_map(map, cp) do
    case :maps.next(:maps.iterator(map)) do
      :none ->
        "{}"

      {key, value, iter} ->
        encode_iter_kv("{\"", ?{, key, value, iter, cp)
    end
  end

  defp encode_map_rest(:none, _cp), do: [?}]

  defp encode_map_rest({key, value, iter}, cp) do
    encode_iter_kv(",\"", ?,, key, value, iter, cp)
  end

  @compile {:inline, encode_iter_kv: 6, encode_pair_kv: 6, encode_val_tail: 5}
  defp encode_iter_kv(qopen, _open, key, value, iter, cp) when is_binary(key) do
    key_io = escape_inner(key, cp)
    tail = encode_map_rest(:maps.next(iter), cp)
    encode_val_tail(qopen, key_io, value, tail, cp)
  end

  defp encode_iter_kv(qopen, _open, key, value, iter, cp)
       when is_atom(key) and key not in [nil, true, false] do
    key_io = escape_inner(Atom.to_string(key), cp)
    tail = encode_map_rest(:maps.next(iter), cp)
    encode_val_tail(qopen, key_io, value, tail, cp)
  end

  defp encode_iter_kv(_qopen, open, key, value, iter, cp) do
    [
      open,
      encode_iodata(key, cp),
      ?:,
      encode_iodata(value, cp) | encode_map_rest(:maps.next(iter), cp)
    ]
  end

  defp encode_pair_kv(qopen, _open, key, value, tail, cp) when is_binary(key) do
    encode_val_tail(qopen, escape_inner(key, cp), value, tail, cp)
  end

  defp encode_pair_kv(qopen, _open, key, value, tail, cp)
       when is_atom(key) and key not in [nil, true, false] do
    encode_val_tail(qopen, escape_inner(Atom.to_string(key), cp), value, tail, cp)
  end

  defp encode_pair_kv(_qopen, open, key, value, tail, cp) do
    [open, encode_iodata(key, cp), ?:, encode_iodata(value, cp) | tail]
  end

  defp encode_val_tail(open, key_io, "", tail, _cp) do
    [open, key_io, "\":\"\"" | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, cp) when is_binary(value) do
    [open, key_io, "\":\"", escape_inner(value, cp), ?" | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, _cp) when is_integer(value) do
    [open, key_io, "\":", Integer.to_string(value) | tail]
  end

  defp encode_val_tail(open, key_io, nil, tail, _cp) do
    [open, key_io, "\":null" | tail]
  end

  defp encode_val_tail(open, key_io, true, tail, _cp) do
    [open, key_io, "\":true" | tail]
  end

  defp encode_val_tail(open, key_io, false, tail, _cp) do
    [open, key_io, "\":false" | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, _cp) when is_float(value) do
    [open, key_io, "\":", :erlang.float_to_binary(value, [:short]) | tail]
  end

  defp encode_val_tail(open, key_io, value, tail, cp) do
    [open, key_io, "\":", encode_iodata(value, cp) | tail]
  end

  @compile {:inline, escape_inner: 2}
  defp escape_inner(binary, cp) do
    case :binary.match(binary, cp) do
      :nomatch -> binary
      {pos, 1} -> escape_rest(binary, pos, cp)
    end
  end

  defp escape_rest(<<byte, rest::binary>>, 0, cp) do
    finish_escape_rest(escape_byte(byte), rest, cp)
  end

  defp escape_rest(binary, pos, cp) do
    <<prefix::binary-size(^pos), byte, rest::binary>> = binary
    [prefix | finish_escape_rest(escape_byte(byte), rest, cp)]
  end

  defp finish_escape_rest(esc, <<>>, _cp), do: [esc]

  defp finish_escape_rest(esc, rest, cp) do
    case :binary.match(rest, cp) do
      :nomatch -> [esc, rest]
      {next_pos, 1} -> [esc | escape_rest(rest, next_pos, cp)]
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
