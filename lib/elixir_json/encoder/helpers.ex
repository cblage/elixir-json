defmodule ElixirJSON.Encoder.Helpers do
  @moduledoc """
  Helper functions for ElixirJSON.Encoder
  """

  alias ElixirJSON.Encoder

  @doc """
  Encodes an Elixir term into a JSON binary using direct built-in dispatch with
  `ElixirJSON.Encoder` protocol fallback for structs and other terms.
  """
  @spec encode(term) :: {:ok, binary} | {:error, term}
  def encode(term) do
    {:ok, encode_into(term, <<>>)}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  @doc """
  Encodes an Elixir term into a JSON binary, raising `ElixirJSON.Encoder.Error` on failure.
  """
  @spec encode!(term) :: binary
  def encode!(term) do
    encode_into(term, <<>>)
  catch
    :throw, {:elixir_json_encode_error, reason} ->
      raise ElixirJSON.Encoder.Error, error_info: reason
  end

  @doc false
  @spec encode_string(binary) :: {:ok, binary} | {:error, term}
  def encode_string(binary) when is_binary(binary) do
    {:ok, encode_string_into(binary, <<?">>)}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  @doc """
  Given an enumerable encode the enumerable as an array.
  """
  @spec enum_encode(Enumerable.t()) :: {:ok, binary} | {:error, term}
  def enum_encode(list) when is_list(list) do
    {:ok, encode_array(list, <<>>)}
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
    {:ok, encode_map(map, <<>>)}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  def dict_encode(list) when is_list(list) do
    {:ok, encode_pairs(list, <<>>)}
  catch
    :throw, {:elixir_json_encode_error, reason} -> {:error, reason}
  end

  def dict_encode(coll) do
    coll |> Enum.to_list() |> dict_encode()
  end

  defp encode_into(nil, acc), do: <<acc::binary, "null">>
  defp encode_into(true, acc), do: <<acc::binary, "true">>
  defp encode_into(false, acc), do: <<acc::binary, "false">>

  defp encode_into(atom, acc) when is_atom(atom) do
    encode_string_into(Atom.to_string(atom), <<acc::binary, ?">>)
  end

  defp encode_into(number, acc) when is_integer(number) do
    <<acc::binary, Integer.to_string(number)::binary>>
  end

  defp encode_into(number, acc) when is_float(number) do
    <<acc::binary, :erlang.float_to_binary(number, [:short])::binary>>
  end

  defp encode_into(binary, acc) when is_binary(binary) do
    encode_string_into(binary, <<acc::binary, ?">>)
  end

  defp encode_into(bitstring, _acc) when is_bitstring(bitstring) do
    throw({:elixir_json_encode_error, :invalid_bitstring})
  end

  defp encode_into([], acc), do: <<acc::binary, "[]">>

  defp encode_into(list, acc) when is_list(list) do
    if Keyword.keyword?(list) do
      encode_pairs(list, acc)
    else
      encode_array(list, acc)
    end
  end

  defp encode_into(map, acc) when is_map(map) and not is_struct(map) do
    encode_map(map, acc)
  end

  defp encode_into(tuple, acc) when is_tuple(tuple) do
    encode_tuple(tuple, acc)
  end

  defp encode_into(term, acc) do
    case Encoder.encode(term) do
      {:ok, encoded} when is_binary(encoded) -> <<acc::binary, encoded::binary>>
      {:error, reason} -> throw({:elixir_json_encode_error, reason})
      other -> throw({:elixir_json_encode_error, other})
    end
  end

  defp encode_array([], acc), do: <<acc::binary, "[]">>

  defp encode_array([head | tail], acc) do
    acc = encode_into(head, <<acc::binary, ?[>>)
    encode_array_rest(tail, acc)
  end

  defp encode_array_rest([], acc), do: <<acc::binary, ?]>>

  defp encode_array_rest([head | tail], acc) do
    acc = encode_into(head, <<acc::binary, ?,>>)
    encode_array_rest(tail, acc)
  end

  defp encode_tuple({}, acc), do: <<acc::binary, "[]">>

  defp encode_tuple(tuple, acc) do
    acc = encode_into(elem(tuple, 0), <<acc::binary, ?[>>)
    encode_tuple_rest(tuple, 1, tuple_size(tuple), acc)
  end

  defp encode_tuple_rest(_tuple, index, size, acc) when index == size do
    <<acc::binary, ?]>>
  end

  defp encode_tuple_rest(tuple, index, size, acc) do
    acc = encode_into(elem(tuple, index), <<acc::binary, ?,>>)
    encode_tuple_rest(tuple, index + 1, size, acc)
  end

  defp encode_pairs([], acc), do: <<acc::binary, "{}">>

  defp encode_pairs([{key, value} | tail], acc) do
    acc = encode_into(key, <<acc::binary, ?{>>)
    acc = encode_into(value, <<acc::binary, ?:>>)
    encode_pairs_rest(tail, acc)
  end

  defp encode_pairs_rest([], acc), do: <<acc::binary, ?}>>

  defp encode_pairs_rest([{key, value} | tail], acc) do
    acc = encode_into(key, <<acc::binary, ?,>>)
    acc = encode_into(value, <<acc::binary, ?:>>)
    encode_pairs_rest(tail, acc)
  end

  defp encode_map(map, acc) do
    case :maps.next(:maps.iterator(map)) do
      :none ->
        <<acc::binary, "{}">>

      {key, value, iter} ->
        acc = encode_into(key, <<acc::binary, ?{>>)
        acc = encode_into(value, <<acc::binary, ?:>>)
        encode_map_rest(:maps.next(iter), acc)
    end
  end

  defp encode_map_rest(:none, acc), do: <<acc::binary, ?}>>

  defp encode_map_rest({key, value, iter}, acc) do
    acc = encode_into(key, <<acc::binary, ?,>>)
    acc = encode_into(value, <<acc::binary, ?:>>)
    encode_map_rest(:maps.next(iter), acc)
  end

  defp encode_string_into(<<>>, acc), do: <<acc::binary, ?">>

  defp encode_string_into(<<?", rest::binary>>, acc),
    do: encode_string_into(rest, <<acc::binary, ?\\, ?">>)

  defp encode_string_into(<<?\\, rest::binary>>, acc),
    do: encode_string_into(rest, <<acc::binary, ?\\, ?\\>>)

  defp encode_string_into(<<?\b, rest::binary>>, acc),
    do: encode_string_into(rest, <<acc::binary, ?\\, ?b>>)

  defp encode_string_into(<<?\f, rest::binary>>, acc),
    do: encode_string_into(rest, <<acc::binary, ?\\, ?f>>)

  defp encode_string_into(<<?\n, rest::binary>>, acc),
    do: encode_string_into(rest, <<acc::binary, ?\\, ?n>>)

  defp encode_string_into(<<?\r, rest::binary>>, acc),
    do: encode_string_into(rest, <<acc::binary, ?\\, ?r>>)

  defp encode_string_into(<<?\t, rest::binary>>, acc),
    do: encode_string_into(rest, <<acc::binary, ?\\, ?t>>)

  defp encode_string_into(<<char, rest::binary>>, acc) when char < 32 do
    encode_string_into(
      rest,
      <<acc::binary, ?\\, ?u, ?0, ?0, hex_digit(div(char, 16)), hex_digit(rem(char, 16))>>
    )
  end

  defp encode_string_into(<<char, rest::binary>>, acc) when char < 128 do
    encode_string_into(rest, <<acc::binary, char>>)
  end

  defp encode_string_into(<<char::utf8, rest::binary>>, acc) do
    encode_string_into(rest, <<acc::binary, char::utf8>>)
  end

  defp encode_string_into(_invalid, _acc) do
    throw({:elixir_json_encode_error, :invalid_utf8})
  end

  defp hex_digit(n) when n < 10, do: ?0 + n
  defp hex_digit(n), do: ?A + n - 10
end
