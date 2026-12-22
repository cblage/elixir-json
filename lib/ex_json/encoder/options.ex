defmodule ExJSON.Encoder.Options do
  @moduledoc false
  @dialyzer :no_improper_lists

  import Bitwise
  import ExJSON.Encoder.Words

  alias ExJSON.Encoder.Helpers
  alias ExJSON.Encoder.Iodata
  alias ExJSON.Encoder.Pretty
  alias ExJSON.Formatter

  @m_pad {0x20202020202020, 0x20202020202000, 0x20202020200000, 0x20202020000000,
          0x20202000000000, 0x20200000000000, 0x20000000000000, 0}

  @small_ints List.to_tuple(for i <- 0..255, do: Integer.to_string(i))
  @small_kv_ints_c List.to_tuple(for i <- 0..255, do: "\":#{i},\"")
  @small_kv_ints_end List.to_tuple(for i <- 0..255, do: "\":#{i}}")
  @small_arr_ints List.to_tuple(for i <- 0..255, do: ",#{i}")

  @spec encode(term(), keyword()) :: {:ok, binary()} | {:error, term()}
  def encode(term, opts) do
    parsed = parse_opts!(opts)
    {:ok, :erlang.iolist_to_binary(do_encode_parsed(term, parsed))}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
    :error, %Protocol.UndefinedError{protocol: ExJSON.Encoder} = e -> {:error, e}
  end

  @spec encode!(term(), keyword()) :: binary()
  def encode!(term, opts) do
    parsed = parse_opts!(opts)
    :erlang.iolist_to_binary(do_encode_parsed(term, parsed))
  catch
    :throw, {:ex_json_encode_error, reason} ->
      raise ExJSON.Encoder.Error, error_info: reason
  end

  @spec encode_to_iodata(term(), keyword()) :: {:ok, iodata()} | {:error, term()}
  def encode_to_iodata(term, opts) do
    parsed = parse_opts!(opts)
    {:ok, do_encode_parsed(term, parsed)}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
    :error, %Protocol.UndefinedError{protocol: ExJSON.Encoder} = e -> {:error, e}
  end

  @spec encode_to_iodata!(term(), keyword()) :: iodata()
  def encode_to_iodata!(term, opts) do
    parsed = parse_opts!(opts)
    do_encode_parsed(term, parsed)
  catch
    :throw, {:ex_json_encode_error, reason} ->
      raise ExJSON.Encoder.Error, error_info: reason
  end

  @doc false
  @spec parse_opts!(keyword()) :: :default | {atom(), atom(), term(), term()}
  def parse_opts!([]), do: :default

  def parse_opts!(opts) when is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "expected keyword list of encode options, got: #{inspect(opts)}"
    end

    case parse_opts_loop(opts, :json, :naive, false, false) do
      {:json, :naive, false} -> :default
      {:json, :naive, pretty} -> {:json, :naive, pretty, Helpers.check_pattern()}
      {escape, maps, pretty} -> {escape, maps, pretty, Helpers.check_pattern()}
    end
  end

  def parse_opts!(opts) do
    raise ArgumentError, "expected keyword list of encode options, got: #{inspect(opts)}"
  end

  @doc false
  def encode_iodata_parsed(term, :default, cc) do
    Helpers.encode_iodata(term, cc)
  end

  def encode_iodata_parsed(term, parsed, _default_cc), do: do_encode_parsed(term, parsed)

  defp parse_opts_loop([{:escape, mode} | rest], _escape, maps, pretty, sort_keys) do
    parse_opts_loop(rest, normalize_escape!(mode), maps, pretty, sort_keys)
  end

  defp parse_opts_loop([{:maps, mode} | rest], escape, _maps, pretty, sort_keys)
       when mode in [:naive, :strict] do
    parse_opts_loop(rest, escape, mode, pretty, sort_keys)
  end

  defp parse_opts_loop([{:maps, other} | _], _escape, _maps, _pretty, _sort_keys) do
    raise ArgumentError, "invalid :maps option: #{inspect(other)} (expected :naive or :strict)"
  end

  defp parse_opts_loop([{:pretty, false} | rest], escape, maps, _pretty, sort_keys) do
    parse_opts_loop(rest, escape, maps, false, sort_keys)
  end

  defp parse_opts_loop([{:pretty, true} | rest], escape, maps, _pretty, sort_keys) do
    parse_opts_loop(rest, escape, maps, Formatter.parse_pretty_opts!([]), sort_keys)
  end

  defp parse_opts_loop([{:pretty, pretty_opts} | rest], escape, maps, _pretty, sort_keys)
       when is_list(pretty_opts) do
    parse_opts_loop(rest, escape, maps, Formatter.parse_pretty_opts!(pretty_opts), sort_keys)
  end

  defp parse_opts_loop([{:pretty, other} | _], _escape, _maps, _pretty, _sort_keys) do
    raise ArgumentError,
          "invalid :pretty option: #{inspect(other)} (expected boolean or keyword list)"
  end

  defp parse_opts_loop([{:sort_keys, val} | rest], escape, maps, pretty, _sort_keys)
       when is_boolean(val) do
    parse_opts_loop(rest, escape, maps, pretty, val)
  end

  defp parse_opts_loop([{:sort_keys, other} | _], _escape, _maps, _pretty, _sort_keys) do
    raise ArgumentError, "invalid :sort_keys option: #{inspect(other)} (expected boolean)"
  end

  defp parse_opts_loop([{key, _} | _], _escape, _maps, _pretty, _sort_keys) do
    raise ArgumentError, "unknown encode option: #{inspect(key)}"
  end

  defp parse_opts_loop([], escape, maps, pretty, false), do: {escape, maps, pretty}
  defp parse_opts_loop([], escape, :naive, pretty, true), do: {escape, :sorted_naive, pretty}
  defp parse_opts_loop([], escape, :strict, pretty, true), do: {escape, :sorted_strict, pretty}

  defp normalize_escape!(:json), do: :json
  defp normalize_escape!(:html_safe), do: :html_safe
  defp normalize_escape!(:javascript_safe), do: :javascript_safe
  defp normalize_escape!(:javascript), do: :javascript_safe
  defp normalize_escape!(:unicode_safe), do: :unicode_safe
  defp normalize_escape!(:unicode), do: :unicode_safe

  defp normalize_escape!(other) do
    raise ArgumentError,
          "invalid :escape option: #{inspect(other)} " <>
            "(expected :json, :html_safe, :javascript_safe, or :unicode_safe)"
  end

  defp do_encode_parsed(term, :default), do: Helpers.encode_iodata_default(term)

  defp do_encode_parsed(term, {escape, maps, false, cc}) do
    encode_value(term, {escape, maps, cc})
  end

  defp do_encode_parsed(term, parsed), do: Pretty.encode_iodata(term, parsed)

  @doc false
  def escape(bin, mode, cc), do: escape_inner(bin, mode, cc)

  @doc false
  def encode_key(key_bin, {escape, _maps, cc}) do
    [?", escape_inner(key_bin, escape, cc) | "\""]
  end

  @doc false
  def encode_value("", _cfg), do: "\"\""

  def encode_value(binary, {escape, _maps, cc}) when is_binary(binary) do
    [?", escape_inner(binary, escape, cc) | "\""]
  end

  def encode_value(number, _cfg) when is_integer(number) and number >= 0 and number < 256 do
    elem(@small_ints, number)
  end

  def encode_value(number, _cfg) when is_integer(number), do: Integer.to_string(number)
  def encode_value(nil, _cfg), do: "null"
  def encode_value(true, _cfg), do: "true"
  def encode_value(false, _cfg), do: "false"

  def encode_value(number, _cfg) when is_float(number),
    do: :erlang.float_to_binary(number, [:short])

  def encode_value(map, _cfg) when is_map(map) and map_size(map) == 0, do: "{}"

  def encode_value(%{__struct__: mod} = struct, cfg) when is_atom(mod) do
    encode_struct(mod, struct, cfg)
  end

  def encode_value(map, {_escape, :naive, _cc} = cfg) when is_map(map) do
    encode_map_naive(map, cfg)
  end

  def encode_value(map, {_escape, :strict, _cc} = cfg) when is_map(map) do
    encode_map_strict(map, cfg)
  end

  def encode_value(map, {_escape, :sorted_naive, _cc} = cfg) when is_map(map) do
    encode_map_sorted(map, false, cfg)
  end

  def encode_value(map, {_escape, :sorted_strict, _cc} = cfg) when is_map(map) do
    encode_map_sorted(map, true, cfg)
  end

  def encode_value([], _cfg), do: "[]"

  def encode_value([head | tail], cfg)
      when is_map(head) and not is_struct(head) and map_size(head) == 0 do
    ["[{}" | encode_array_rest(tail, cfg)]
  end

  def encode_value([head | tail], {_escape, :naive, _cc} = cfg)
      when is_map(head) and not is_struct(head) do
    [?[, encode_map_naive(head, cfg) | encode_array_rest(tail, cfg)]
  end

  def encode_value([head | tail], {_escape, :strict, _cc} = cfg)
      when is_map(head) and not is_struct(head) do
    [?[, encode_map_strict(head, cfg) | encode_array_rest(tail, cfg)]
  end

  def encode_value(["" | tail], cfg), do: ["[\"\"" | encode_array_rest(tail, cfg)]

  def encode_value([head | tail], {escape, _maps, cc} = cfg) when is_binary(head) do
    ["[\"", escape_inner(head, escape, cc), ?" | encode_array_rest(tail, cfg)]
  end

  def encode_value([head | tail], cfg) when is_integer(head) and head >= 0 and head < 256 do
    [?[, elem(@small_ints, head) | encode_array_rest(tail, cfg)]
  end

  def encode_value([head | tail], cfg) when is_integer(head) do
    [?[, Integer.to_string(head) | encode_array_rest(tail, cfg)]
  end

  def encode_value([head | tail], cfg) when is_float(head) do
    [?[, :erlang.float_to_binary(head, [:short]) | encode_array_rest(tail, cfg)]
  end

  def encode_value([{key, _} | _] = list, cfg) when is_atom(key) do
    if keyword_list?(list) do
      encode_keyword_pairs(list, cfg)
    else
      encode_array(list, cfg)
    end
  end

  def encode_value([head | tail], cfg) do
    [?[, encode_value(head, cfg) | encode_array_rest(tail, cfg)]
  end

  def encode_value(atom, {escape, _maps, cc}) when is_atom(atom) do
    [?", escape_inner(Atom.to_string(atom), escape, cc) | "\""]
  end

  def encode_value({}, _cfg), do: "[]"

  def encode_value(tuple, cfg) when is_tuple(tuple) do
    [?[, encode_value(elem(tuple, 0), cfg) | encode_tuple_rest(tuple, 1, tuple_size(tuple), cfg)]
  end

  def encode_value(bitstring, _cfg) when is_bitstring(bitstring) do
    throw({:ex_json_encode_error, :invalid_bitstring})
  end

  def encode_value(term, cfg) do
    Iodata.encode_iodata(term, cfg)
  end

  defp encode_struct(DateTime, val, _cfg), do: [?", DateTime.to_iso8601(val) | "\""]
  defp encode_struct(NaiveDateTime, val, _cfg), do: [?", NaiveDateTime.to_iso8601(val) | "\""]
  defp encode_struct(Date, val, _cfg), do: [?", Date.to_iso8601(val) | "\""]
  defp encode_struct(Time, val, _cfg), do: [?", Time.to_iso8601(val) | "\""]

  if Code.ensure_loaded?(Duration) do
    defp encode_struct(Duration, val, _cfg), do: [?", Duration.to_iso8601(val) | "\""]
  end

  if Code.ensure_loaded?(Decimal) do
    defp encode_struct(Decimal, val, _cfg), do: [?", Decimal.to_string(val, :normal) | "\""]
  end

  defp encode_struct(ExJSON.Fragment, %{encode: fun}, cfg), do: fun.(cfg)
  defp encode_struct(ExJSON.OrderedObject, %{values: []}, _cfg), do: "{}"
  defp encode_struct(ExJSON.OrderedObject, %{values: values}, cfg), do: encode_pairs(values, cfg)
  defp encode_struct(_mod, struct, cfg), do: Iodata.encode_iodata(struct, cfg)

  @doc false
  def encode_pairs([], _cfg), do: "{}"
  def encode_pairs(pairs, {_escape, :naive, _cc} = cfg), do: encode_pairs_naive(pairs, cfg)
  def encode_pairs(pairs, {_escape, :sorted_naive, _cc} = cfg), do: encode_pairs_naive(pairs, cfg)
  def encode_pairs(pairs, {_escape, :strict, _cc} = cfg), do: encode_pairs_strict(pairs, cfg)

  def encode_pairs(pairs, {_escape, :sorted_strict, _cc} = cfg),
    do: encode_pairs_strict(pairs, cfg)

  defp encode_keyword_pairs(pairs, {_escape, :sorted_naive, _cc} = cfg),
    do: encode_sorted_raw_pairs(pairs, false, cfg)

  defp encode_keyword_pairs(pairs, {_escape, :sorted_strict, _cc} = cfg),
    do: encode_sorted_raw_pairs(pairs, true, cfg)

  defp encode_keyword_pairs(pairs, cfg), do: encode_pairs(pairs, cfg)

  defp encode_map_sorted(map, strict?, cfg) do
    map
    |> :maps.to_list()
    |> encode_sorted_raw_pairs(strict?, cfg)
  end

  defp encode_sorted_raw_pairs(pairs, strict?, {escape, _maps, cc} = cfg) do
    sorted = :lists.keysort(1, Enum.map(pairs, fn {k, v} -> {raw_key_bin(k), v} end))
    encode_sorted_entries(sorted, strict?, escape, cc, cfg)
  end

  defp raw_key_bin(key) when is_binary(key), do: key
  defp raw_key_bin(key) when is_atom(key), do: Atom.to_string(key)
  defp raw_key_bin(key) when is_integer(key), do: Integer.to_string(key)
  defp raw_key_bin(key), do: String.Chars.to_string(key)

  defp encode_sorted_entries([{key, value}], _strict?, escape, cc, cfg) do
    ["{\"" | encode_val_close(escape_inner(key, escape, cc), value, cfg)]
  end

  defp encode_sorted_entries([{key, value} | rest], strict?, escape, cc, cfg) do
    escaped = escape_inner(key, escape, cc)
    tail_io = encode_sorted_rest(rest, key, strict?, escape, cc, cfg)
    ["{\"" | encode_val_comma(escaped, value, tail_io, cfg)]
  end

  defp encode_sorted_rest([{key, value}], prev_key, strict?, escape, cc, cfg) do
    escaped = escape_inner(key, escape, cc)

    if strict? and key == prev_key do
      throw({:ex_json_encode_error, {:duplicate_key, strict_key_bin(escaped)}})
    end

    encode_val_close(escaped, value, cfg)
  end

  defp encode_sorted_rest([{key, value} | rest], prev_key, strict?, escape, cc, cfg) do
    escaped = escape_inner(key, escape, cc)

    if strict? and key == prev_key do
      throw({:ex_json_encode_error, {:duplicate_key, strict_key_bin(escaped)}})
    end

    tail_io = encode_sorted_rest(rest, key, strict?, escape, cc, cfg)
    encode_val_comma(escaped, value, tail_io, cfg)
  end

  defp encode_map_naive(map, {escape, _maps, cc} = cfg) do
    {key, value, iter} = :maps.next(:maps.iterator(map))
    acc = encode_val_close(encode_map_key(key, escape, cc), value, cfg)

    case :maps.next(iter) do
      :none -> ["{\"" | acc]
      next -> encode_map_naive_loop(next, cfg, acc)
    end
  end

  defp encode_map_naive_loop({key, value, iter}, {escape, _maps, cc} = cfg, acc) do
    acc2 = encode_val_comma(encode_map_key(key, escape, cc), value, acc, cfg)

    case :maps.next(iter) do
      :none -> ["{\"" | acc2]
      next -> encode_map_naive_loop(next, cfg, acc2)
    end
  end

  # Escaping is injective and map keys are unique terms, so homogeneous binary-key or atom-key
  # maps cannot produce duplicate JSON keys; only mixed-key-type maps need a visited set.
  defp encode_map_strict(map, {escape, _maps, cc} = cfg) do
    case :maps.next(:maps.iterator(map)) do
      {key, value, iter} when is_binary(key) ->
        acc = encode_val_close(escape_inner(key, escape, cc), value, cfg)

        case :maps.next(iter) do
          :none -> ["{\"" | acc]
          next -> encode_map_strict_bin(next, map, cfg, acc)
        end

      {key, value, iter} when is_atom(key) ->
        acc = encode_val_close(escape_inner(Atom.to_string(key), escape, cc), value, cfg)

        case :maps.next(iter) do
          :none -> ["{\"" | acc]
          next -> encode_map_strict_atom(next, map, cfg, acc)
        end

      _other ->
        encode_map_strict_mixed(map, cfg)
    end
  end

  defp encode_map_strict_bin({key, value, iter}, map, {escape, _maps, cc} = cfg, acc)
       when is_binary(key) do
    acc2 = encode_val_comma(escape_inner(key, escape, cc), value, acc, cfg)

    case :maps.next(iter) do
      :none -> ["{\"" | acc2]
      next -> encode_map_strict_bin(next, map, cfg, acc2)
    end
  end

  defp encode_map_strict_bin(other, map, {escape, _maps, cc} = cfg, acc) do
    visited = collect_strict_bin_visited(:maps.next(:maps.iterator(map)), escape, cc, %{})
    encode_map_strict_loop(other, cfg, visited, acc)
  end

  defp encode_map_strict_atom({key, value, iter}, map, {escape, _maps, cc} = cfg, acc)
       when is_atom(key) do
    acc2 = encode_val_comma(escape_inner(Atom.to_string(key), escape, cc), value, acc, cfg)

    case :maps.next(iter) do
      :none -> ["{\"" | acc2]
      next -> encode_map_strict_atom(next, map, cfg, acc2)
    end
  end

  defp encode_map_strict_atom(other, map, {escape, _maps, cc} = cfg, acc) do
    visited = collect_strict_atom_visited(:maps.next(:maps.iterator(map)), escape, cc, %{})
    encode_map_strict_loop(other, cfg, visited, acc)
  end

  defp collect_strict_bin_visited({key, _value, iter}, escape, cc, visited)
       when is_binary(key) do
    k_bin = strict_key_bin(escape_inner(key, escape, cc))
    collect_strict_bin_visited(:maps.next(iter), escape, cc, Map.put(visited, k_bin, true))
  end

  defp collect_strict_bin_visited(_other, _escape, _cc, visited), do: visited

  defp collect_strict_atom_visited({key, _value, iter}, escape, cc, visited)
       when is_atom(key) do
    k_bin = strict_key_bin(escape_inner(Atom.to_string(key), escape, cc))
    collect_strict_atom_visited(:maps.next(iter), escape, cc, Map.put(visited, k_bin, true))
  end

  defp collect_strict_atom_visited(_other, _escape, _cc, visited), do: visited

  defp encode_map_strict_mixed(map, {escape, _maps, cc} = cfg) do
    {key, value, iter} = :maps.next(:maps.iterator(map))
    k_bin = strict_key_bin(encode_map_key(key, escape, cc))
    acc = encode_val_close(k_bin, value, cfg)

    case :maps.next(iter) do
      :none -> ["{\"" | acc]
      next -> encode_map_strict_loop(next, cfg, %{k_bin => true}, acc)
    end
  end

  defp encode_map_strict_loop({key, value, iter}, {escape, _maps, cc} = cfg, visited, acc) do
    k_bin = strict_key_bin(encode_map_key(key, escape, cc))

    case visited do
      %{^k_bin => _} ->
        throw({:ex_json_encode_error, {:duplicate_key, k_bin}})

      _ ->
        acc2 = encode_val_comma(k_bin, value, acc, cfg)

        case :maps.next(iter) do
          :none -> ["{\"" | acc2]
          next -> encode_map_strict_loop(next, cfg, Map.put(visited, k_bin, true), acc2)
        end
    end
  end

  defp encode_pairs_naive([{key, value}], {escape, _maps, cc} = cfg) do
    ["{\"" | encode_val_close(encode_map_key(key, escape, cc), value, cfg)]
  end

  defp encode_pairs_naive([{key, value} | tail], {escape, _maps, cc} = cfg) do
    [
      "{\""
      | encode_val_comma(
          encode_map_key(key, escape, cc),
          value,
          encode_pairs_rest(tail, cfg),
          cfg
        )
    ]
  end

  defp encode_pairs_rest([{key, value}], {escape, _maps, cc} = cfg) do
    encode_val_close(encode_map_key(key, escape, cc), value, cfg)
  end

  defp encode_pairs_rest([{key, value} | tail], {escape, _maps, cc} = cfg) do
    encode_val_comma(encode_map_key(key, escape, cc), value, encode_pairs_rest(tail, cfg), cfg)
  end

  defp encode_pairs_strict([{key, value}], {escape, _maps, cc} = cfg) do
    k_bin = strict_key_bin(encode_map_key(key, escape, cc))
    ["{\"" | encode_val_close(k_bin, value, cfg)]
  end

  defp encode_pairs_strict([{k1, v1}, {k2, v2}], {escape, _maps, cc} = cfg) do
    kb1 = strict_key_bin(encode_map_key(k1, escape, cc))
    kb2 = strict_key_bin(encode_map_key(k2, escape, cc))
    if kb1 == kb2, do: throw({:ex_json_encode_error, {:duplicate_key, kb2}})
    ["{\"" | encode_val_comma(kb1, v1, encode_val_close(kb2, v2, cfg), cfg)]
  end

  defp encode_pairs_strict([{key, value} | tail], {escape, _maps, cc} = cfg) do
    k_bin = strict_key_bin(encode_map_key(key, escape, cc))
    rest_io = encode_pairs_strict_klist(tail, cfg, [{k_bin, true}], 1)
    ["{\"" | encode_val_comma(k_bin, value, rest_io, cfg)]
  end

  defp encode_pairs_strict_klist([{key, value}], {escape, _maps, cc} = cfg, klist, cnt) do
    k_bin = strict_key_bin(encode_map_key(key, escape, cc))
    all_keys = [{k_bin, true} | klist]
    total = cnt + 1

    if map_size(:maps.from_list(all_keys)) != total do
      throw(
        {:ex_json_encode_error, {:duplicate_key, find_dup_key(:lists.reverse(all_keys), %{})}}
      )
    end

    encode_val_close(k_bin, value, cfg)
  end

  defp encode_pairs_strict_klist([{key, value} | tail], {escape, _maps, cc} = cfg, klist, cnt) do
    k_bin = strict_key_bin(encode_map_key(key, escape, cc))
    rest_io = encode_pairs_strict_klist(tail, cfg, [{k_bin, true} | klist], cnt + 1)
    encode_val_comma(k_bin, value, rest_io, cfg)
  end

  defp find_dup_key([{k, _} | rest], seen) do
    case seen do
      %{^k => _} -> k
      _ -> find_dup_key(rest, Map.put(seen, k, true))
    end
  end

  @compile {:inline,
            encode_map_key: 3, strict_key_bin: 1, encode_val_close: 3, encode_val_comma: 4}
  defp strict_key_bin(bin) when is_binary(bin), do: bin
  defp strict_key_bin(io), do: :erlang.iolist_to_binary(io)

  defp encode_map_key(key, escape, cc) when is_binary(key), do: escape_inner(key, escape, cc)

  defp encode_map_key(key, escape, cc) when is_atom(key),
    do: escape_inner(Atom.to_string(key), escape, cc)

  defp encode_map_key(key, escape, cc), do: encode_other_key(key, escape, cc)

  defp encode_other_key(key, _escape, _cc) when is_integer(key) and key >= 0 and key < 256 do
    elem(@small_ints, key)
  end

  defp encode_other_key(key, _escape, _cc) when is_integer(key), do: Integer.to_string(key)

  defp encode_other_key(key, escape, cc),
    do: escape_inner(String.Chars.to_string(key), escape, cc)

  defp encode_val_close(key_io, "", _cfg), do: [key_io | "\":\"\"}"]

  defp encode_val_close(key_io, value, {escape, _maps, cc}) when is_binary(value) do
    [key_io, "\":\"", escape_inner(value, escape, cc) | "\"}"]
  end

  defp encode_val_close(key_io, value, _cfg)
       when is_integer(value) and value >= 0 and value < 256 do
    [key_io | elem(@small_kv_ints_end, value)]
  end

  defp encode_val_close(key_io, value, _cfg) when is_integer(value) do
    [key_io, "\":", Integer.to_string(value) | "}"]
  end

  defp encode_val_close(key_io, nil, _cfg), do: [key_io | "\":null}"]
  defp encode_val_close(key_io, true, _cfg), do: [key_io | "\":true}"]
  defp encode_val_close(key_io, false, _cfg), do: [key_io | "\":false}"]

  defp encode_val_close(key_io, value, _cfg) when is_float(value) do
    [key_io, "\":", :erlang.float_to_binary(value, [:short]) | "}"]
  end

  defp encode_val_close(key_io, value, cfg) do
    [key_io, "\":", encode_value(value, cfg) | "}"]
  end

  defp encode_val_comma(key_io, "", acc, _cfg), do: [key_io, ~S/":"","/ | acc]

  defp encode_val_comma(key_io, value, acc, {escape, _maps, cc}) when is_binary(value) do
    [key_io, "\":\"", escape_inner(value, escape, cc), "\",\"" | acc]
  end

  defp encode_val_comma(key_io, value, acc, _cfg)
       when is_integer(value) and value >= 0 and value < 256 do
    [key_io, elem(@small_kv_ints_c, value) | acc]
  end

  defp encode_val_comma(key_io, value, acc, _cfg) when is_integer(value) do
    [key_io, "\":", Integer.to_string(value), ",\"" | acc]
  end

  defp encode_val_comma(key_io, nil, acc, _cfg), do: [key_io, "\":null,\"" | acc]
  defp encode_val_comma(key_io, true, acc, _cfg), do: [key_io, "\":true,\"" | acc]
  defp encode_val_comma(key_io, false, acc, _cfg), do: [key_io, "\":false,\"" | acc]

  defp encode_val_comma(key_io, value, acc, _cfg) when is_float(value) do
    [key_io, "\":", :erlang.float_to_binary(value, [:short]), ",\"" | acc]
  end

  defp encode_val_comma(key_io, value, acc, cfg) do
    [key_io, "\":", encode_value(value, cfg), ",\"" | acc]
  end

  defp encode_array([head | tail], cfg),
    do: [?[, encode_value(head, cfg) | encode_array_rest(tail, cfg)]

  defp encode_array_rest([], _cfg), do: [?]]

  defp encode_array_rest([head | tail], cfg)
       when is_map(head) and not is_struct(head) and map_size(head) == 0 do
    [",{}" | encode_array_rest(tail, cfg)]
  end

  defp encode_array_rest([head | tail], {_escape, :naive, _cc} = cfg)
       when is_map(head) and not is_struct(head) do
    [?,, encode_map_naive(head, cfg) | encode_array_rest(tail, cfg)]
  end

  defp encode_array_rest([head | tail], {_escape, :strict, _cc} = cfg)
       when is_map(head) and not is_struct(head) do
    [?,, encode_map_strict(head, cfg) | encode_array_rest(tail, cfg)]
  end

  defp encode_array_rest(["" | tail], cfg), do: [",\"\"" | encode_array_rest(tail, cfg)]

  defp encode_array_rest([head | tail], {escape, _maps, cc} = cfg) when is_binary(head) do
    [",\"", escape_inner(head, escape, cc), ?" | encode_array_rest(tail, cfg)]
  end

  defp encode_array_rest([head | tail], cfg)
       when is_integer(head) and head >= 0 and head < 256 do
    [elem(@small_arr_ints, head) | encode_array_rest(tail, cfg)]
  end

  defp encode_array_rest([head | tail], cfg) when is_integer(head) do
    [?,, Integer.to_string(head) | encode_array_rest(tail, cfg)]
  end

  defp encode_array_rest([head | tail], cfg) when is_float(head) do
    [?,, :erlang.float_to_binary(head, [:short]) | encode_array_rest(tail, cfg)]
  end

  defp encode_array_rest([nil | tail], cfg), do: [",null" | encode_array_rest(tail, cfg)]
  defp encode_array_rest([true | tail], cfg), do: [",true" | encode_array_rest(tail, cfg)]
  defp encode_array_rest([false | tail], cfg), do: [",false" | encode_array_rest(tail, cfg)]

  defp encode_array_rest([head | tail], cfg),
    do: [?,, encode_value(head, cfg) | encode_array_rest(tail, cfg)]

  defp encode_tuple_rest(_tuple, idx, size, _cfg) when idx == size, do: [?]]

  defp encode_tuple_rest(tuple, idx, size, cfg) do
    [?,, encode_value(elem(tuple, idx), cfg) | encode_tuple_rest(tuple, idx + 1, size, cfg)]
  end

  defp keyword_list?([{key, _} | tail]) when is_atom(key), do: keyword_list?(tail)
  defp keyword_list?([]), do: true
  defp keyword_list?(_), do: false

  defp escape_inner(bin, :json, cc), do: Helpers.escape_inner_json(bin, cc)

  # A string of up to 7 bytes is tested as one number, without a match context.
  for {mode, st} <- [html_safe: :html, javascript_safe: :js, unicode_safe: :unicode] do
    defp escape_inner(bin, unquote(mode), _cc) do
      sz = byte_size(bin)

      if sz <= 7 and unquote(:"#{st}_clean7?")(:binary.decode_unsigned(bin) ||| elem(@m_pad, sz)),
        do: bin,
        else: unquote(:"#{st}_text")(bin, bin)
    end
  end

  def_escape(:html, special: [?/, ?<], lines: true)
  def_escape(:js, lines: true)
  def_escape(:unicode, ascii: true)
end
