defmodule ExJSON.Encoder.Helpers do
  @moduledoc """
  Helper functions for ExJSON.Encoder
  """

  @dialyzer :no_improper_lists

  import Bitwise
  import ExJSON.Encoder.Words

  alias ExJSON.Encoder.Iodata

  @check_pattern_key {__MODULE__, :check_pattern}
  @check_patterns Enum.map([?", ?\\] ++ Enum.to_list(0..31) ++ Enum.to_list(128..255), &<<&1>>)

  # Borrow-free 56-bit SWAR constants, space-padding masks, and 0..255 integer literal tables.
  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @flip2_7 0x02020202020202
  @add5f_7 0x5F5F5F5F5F5F5F
  @bslh7 0x5C5C5C5C5C5C5C
  @small_ints List.to_tuple(for i <- 0..255, do: Integer.to_string(i))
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
    :error, %Protocol.UndefinedError{protocol: ExJSON.Encoder} = e -> {:error, e}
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
    :error, %Protocol.UndefinedError{protocol: ExJSON.Encoder} = e -> {:error, e}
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
    :error, %Protocol.UndefinedError{protocol: ExJSON.Encoder} = e -> {:error, e}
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
    :error, %Protocol.UndefinedError{protocol: ExJSON.Encoder} = e -> {:error, e}
  end

  def dict_encode([]), do: {:ok, "{}"}

  def dict_encode(list) when is_list(list) do
    {:ok, :erlang.iolist_to_binary(encode_pairs(list, check_pattern()))}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
    :error, %Protocol.UndefinedError{protocol: ExJSON.Encoder} = e -> {:error, e}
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
  def encode_iodata_default(term), do: encode_iodata(term, check_pattern())

  @doc false
  def encode_pairs_default(pairs, cc \\ check_pattern()), do: encode_pairs(pairs, cc)

  @doc false
  def escape_inner_json(binary, cc \\ check_pattern()), do: escape_inner(binary, cc)

  @doc false
  def encode_iodata("", _cc), do: "\"\""

  def encode_iodata(binary, cc) when is_binary(binary) do
    [?", escape_inner(binary, cc) | "\""]
  end

  def encode_iodata(number, _cc) when is_integer(number) and number >= 0 and number < 256 do
    elem(@small_ints, number)
  end

  def encode_iodata(number, _cc) when is_integer(number) do
    Integer.to_string(number)
  end

  def encode_iodata(nil, _cc), do: "null"
  def encode_iodata(true, _cc), do: "true"
  def encode_iodata(false, _cc), do: "false"

  def encode_iodata(number, _cc) when is_float(number) do
    :erlang.float_to_binary(number, [:short])
  end

  def encode_iodata(map, _cc) when is_map(map) and map_size(map) == 0 do
    "{}"
  end

  def encode_iodata(%{__struct__: mod} = struct, cc) when is_atom(mod) do
    encode_struct(mod, struct, cc)
  end

  def encode_iodata(map, cc) when is_map(map) do
    encode_map(map, cc)
  end

  def encode_iodata([], _cc), do: "[]"

  def encode_iodata([head | tail], cc)
      when is_map(head) and not is_struct(head) and map_size(head) == 0 do
    ["[{}" | encode_array_rest(tail, cc)]
  end

  def encode_iodata([head | tail], cc) when is_map(head) and not is_struct(head) do
    [?[, encode_map(head, cc) | encode_array_rest(tail, cc)]
  end

  def encode_iodata(["" | tail], cc) do
    ["[\"\"" | encode_array_rest(tail, cc)]
  end

  def encode_iodata([head | tail], cc) when is_binary(head) do
    ["[\"", escape_inner(head, cc), ?" | encode_array_rest(tail, cc)]
  end

  def encode_iodata([head | tail], cc) when is_integer(head) and head >= 0 and head < 256 do
    [?[, elem(@small_ints, head) | encode_array_rest(tail, cc)]
  end

  def encode_iodata([head | tail], cc) when is_integer(head) do
    [?[, Integer.to_string(head) | encode_array_rest(tail, cc)]
  end

  def encode_iodata([head | tail], cc) when is_float(head) do
    [?[, :erlang.float_to_binary(head, [:short]) | encode_array_rest(tail, cc)]
  end

  def encode_iodata([{key, _} | _] = list, cc) when is_atom(key) do
    if keyword_list?(list) do
      encode_pairs(list, cc)
    else
      encode_array(list, cc)
    end
  end

  def encode_iodata([head | tail], cc) do
    [?[, encode_iodata(head, cc) | encode_array_rest(tail, cc)]
  end

  def encode_iodata(atom, cc) when is_atom(atom) do
    [?", escape_inner(Atom.to_string(atom), cc) | "\""]
  end

  def encode_iodata({}, _cc), do: "[]"

  def encode_iodata(tuple, cc) when is_tuple(tuple) do
    [
      ?[,
      encode_iodata(elem(tuple, 0), cc)
      | encode_tuple_rest(tuple, 1, tuple_size(tuple), cc)
    ]
  end

  def encode_iodata(bitstring, _cc) when is_bitstring(bitstring) do
    throw({:ex_json_encode_error, :invalid_bitstring})
  end

  def encode_iodata(term, cc) do
    Iodata.encode_iodata(term, {:default, cc})
  end

  defp encode_struct(DateTime, val, _cc), do: [?", DateTime.to_iso8601(val) | "\""]
  defp encode_struct(NaiveDateTime, val, _cc), do: [?", NaiveDateTime.to_iso8601(val) | "\""]
  defp encode_struct(Date, val, _cc), do: [?", Date.to_iso8601(val) | "\""]
  defp encode_struct(Time, val, _cc), do: [?", Time.to_iso8601(val) | "\""]

  if Code.ensure_loaded?(Duration) do
    defp encode_struct(Duration, val, _cc), do: [?", Duration.to_iso8601(val) | "\""]
  end

  if Code.ensure_loaded?(Decimal) do
    defp encode_struct(Decimal, val, _cc), do: [?", Decimal.to_string(val, :normal) | "\""]
  end

  defp encode_struct(ExJSON.Fragment, %{encode: fun}, cc), do: fun.({:default, cc})
  defp encode_struct(ExJSON.OrderedObject, %{values: []}, _cc), do: "{}"
  defp encode_struct(ExJSON.OrderedObject, %{values: values}, cc), do: encode_pairs(values, cc)
  defp encode_struct(_mod, struct, cc), do: Iodata.encode_iodata(struct, {:default, cc})

  @doc false
  def validate_custom_utf8!(encoded) when is_binary(encoded) do
    if String.valid?(encoded) do
      encoded
    else
      throw({:ex_json_encode_error, :invalid_utf8})
    end
  end

  @doc false
  def validate_custom_utf8_iodata!(encoded) when is_binary(encoded) do
    validate_custom_utf8!(encoded)
  end

  def validate_custom_utf8_iodata!(encoded) do
    bin =
      try do
        :erlang.iolist_to_binary(encoded)
      rescue
        ArgumentError -> throw({:ex_json_encode_error, :invalid_utf8})
      end

    validate_custom_utf8!(bin)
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

  defp encode_pairs([{key, value}], cc) do
    ["{\"" | encode_val_close(encode_map_key(key, cc), value, cc)]
  end

  defp encode_pairs([{key, value} | tail], cc) do
    ["{\"" | encode_val_comma(encode_map_key(key, cc), value, encode_pairs_rest(tail, cc), cc)]
  end

  defp encode_pairs_rest([{key, value}], cc) do
    encode_val_close(encode_map_key(key, cc), value, cc)
  end

  defp encode_pairs_rest([{key, value} | tail], cc) do
    encode_val_comma(encode_map_key(key, cc), value, encode_pairs_rest(tail, cc), cc)
  end

  defp encode_map(map, cc) do
    {key, value, iter} = :maps.next(:maps.iterator(map))
    acc = encode_val_close(encode_map_key(key, cc), value, cc)

    case :maps.next(iter) do
      :none -> ["{\"" | acc]
      next -> encode_map_str_loop(next, cc, acc)
    end
  end

  defp encode_map_str_loop({key, value, iter}, cc, acc) do
    acc2 = encode_val_comma(encode_map_key(key, cc), value, acc, cc)

    case :maps.next(iter) do
      :none -> ["{\"" | acc2]
      next -> encode_map_str_loop(next, cc, acc2)
    end
  end

  @compile {:inline, encode_map_key: 2, encode_val_close: 3, encode_val_comma: 4}
  defp encode_map_key(key, cc) when is_binary(key), do: escape_inner(key, cc)
  defp encode_map_key(key, cc) when is_atom(key), do: escape_inner(Atom.to_string(key), cc)
  defp encode_map_key(key, cc), do: encode_other_key(key, cc)

  defp encode_other_key(key, _cc) when is_integer(key) and key >= 0 and key < 256 do
    elem(@small_ints, key)
  end

  defp encode_other_key(key, _cc) when is_integer(key), do: Integer.to_string(key)
  defp encode_other_key(key, cc), do: escape_inner(String.Chars.to_string(key), cc)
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

  @compile {:inline, escape_inner: 2}
  defp escape_inner(binary, _cc) do
    sz = byte_size(binary)

    if sz <= 7 do
      w = :binary.decode_unsigned(binary) ||| elem(@m_pad, sz)

      # The compiler does not inline a call that is nested in an inlined function, so this is
      # json_clean7?/1 written out.
      if (bxor(w, @flip2_7) + @add5f_7 &&& bxor(w, @bslh7) + @low7 &&& @high7) == @high7 do
        binary
      else
        json_text(binary, binary)
      end
    else
      json_text(binary, binary)
    end
  end

  def_escape(:json)
end
