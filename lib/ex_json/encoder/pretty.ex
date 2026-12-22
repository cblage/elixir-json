defmodule ExJSON.Encoder.Pretty.Level do
  @moduledoc false
  @dialyzer :no_improper_lists

  import Record

  # The text between the entries of a container at one nesting level. `nested` is the context of the
  # containers inside it. A name with `str` contains the quote of the string next to that text.
  defrecord :object, [
    :nested,
    :open,
    :colon,
    :colon_str,
    :comma,
    :str_comma,
    :close,
    :str_close
  ]

  defrecord :array, [
    :nested,
    :open,
    :open_str,
    :comma,
    :comma_str,
    :str_comma,
    :str_comma_str,
    :close,
    :str_close
  ]

  # `outer` is the line break with the indentation of the container, `inner` that of its entries.
  def object(depth, outer, indent, colon) do
    inner = :erlang.iolist_to_binary([outer | indent])

    object(
      nested: {depth + 1, inner},
      open: ["{", inner | "\""],
      colon: ["\":" | colon],
      colon_str: ["\":", colon | "\""],
      comma: [",", inner | "\""],
      str_comma: ["\",", inner | "\""],
      close: [outer | "}"],
      str_close: ["\"", outer | "}"]
    )
  end

  def array(depth, outer, indent) do
    inner = :erlang.iolist_to_binary([outer | indent])

    array(
      nested: {depth + 1, inner},
      open: ["[" | inner],
      open_str: ["[", inner | "\""],
      comma: ["," | inner],
      comma_str: [",", inner | "\""],
      str_comma: ["\"," | inner],
      str_comma_str: ["\",", inner | "\""],
      close: [outer | "]"],
      str_close: ["\"", outer | "]"]
    )
  end

  # Levels 0..max of the default style, with binaries as text and an integer as the nested context.
  def default_levels(max, build) do
    List.to_tuple(
      for depth <- 0..max do
        outer = "\n" <> String.duplicate("  ", depth)
        [name, nested | text] = depth |> build.(outer) |> Tuple.to_list()
        nested = if depth < max, do: depth + 1, else: nested
        List.to_tuple([name, nested | Enum.map(text, &IO.iodata_to_binary/1)])
      end
    )
  end
end

defmodule ExJSON.Encoder.Pretty do
  # Encodes with `pretty:` in one pass. The result is equal to the compact JSON after
  # ExJSON.Formatter.pretty_print/2.
  @moduledoc false
  @dialyzer :no_improper_lists

  import ExJSON.Encoder.Pretty.Level, only: [array: 2, object: 2]
  import Record

  alias ExJSON.Encoder.Helpers
  alias ExJSON.Encoder.Iodata
  alias ExJSON.Encoder.Options
  alias ExJSON.Encoder.Pretty.Level
  alias ExJSON.Formatter

  # `token` holds the options for fragments and custom encoders, which write compact JSON.
  defrecordp :config, [:escape, :maps, :cc, :token, :indent, :colon, :style]

  @max_level 16
  @objects Level.default_levels(@max_level, &Level.object(&1, &2, "  ", " "))
  @arrays Level.default_levels(@max_level, &Level.array(&1, &2, "  "))
  @small_ints List.to_tuple(for i <- 0..255, do: Integer.to_string(i))

  # The context `ctx` is the nesting depth if the text of that level is in @objects and @arrays.
  # Otherwise it is {depth, line_break}, where line_break includes the indentation of that depth.
  def encode_iodata(term, {escape, maps, style, cc}) do
    {indent, line, colon} = Formatter.separators(style)
    ctx = if {indent, line, colon} == {"  ", "\n", " "}, do: 0, else: {0, line}
    token = if escape == :json and maps == :naive, do: {:default, cc}, else: {escape, maps, cc}

    cfg =
      config(
        escape: escape,
        maps: maps,
        cc: cc,
        token: token,
        indent: indent,
        colon: colon,
        style: style
      )

    value(term, ctx, cfg)
  end

  def token(config(token: token)), do: token

  # Adds line breaks and indentation to compact JSON.
  def embed(io, {depth, _line_break}, cfg), do: embed(io, depth, cfg)

  def embed(io, depth, config(style: style)),
    do: Formatter.pretty_nested_to_iodata(io, depth, style)

  # The fields of a derived struct, as {name, value} pairs.
  def fields(fields, ctx, cfg) do
    level = object_level(ctx, cfg)
    [object(level, :open) | fields_rest(fields, level, cfg)]
  end

  defp fields_rest([{key, value}], level, cfg), do: last(key(key, cfg), value, level, cfg)

  defp fields_rest([{key, value} | tail], level, cfg),
    do: [entry(key(key, cfg), value, [], level, cfg) | fields_rest(tail, level, cfg)]

  defp object_level({depth, line_break}, config(indent: indent, colon: colon)),
    do: Level.object(depth, line_break, indent, colon)

  defp object_level(depth, _cfg), do: elem(@objects, depth)

  defp array_level({depth, line_break}, config(indent: indent)),
    do: Level.array(depth, line_break, indent)

  defp array_level(depth, _cfg), do: elem(@arrays, depth)

  defp value(bin, _ctx, cfg) when is_binary(bin), do: [?", escape(bin, cfg) | "\""]
  defp value(int, _ctx, _cfg) when int in 0..255, do: elem(@small_ints, int)
  defp value(int, _ctx, _cfg) when is_integer(int), do: Integer.to_string(int)
  defp value(nil, _ctx, _cfg), do: "null"
  defp value(true, _ctx, _cfg), do: "true"
  defp value(false, _ctx, _cfg), do: "false"
  defp value(num, _ctx, _cfg) when is_float(num), do: :erlang.float_to_binary(num, [:short])
  defp value(map, _ctx, _cfg) when map_size(map) == 0, do: "{}"

  defp value(%ExJSON.Fragment{encode: encode}, ctx, cfg),
    do: cfg |> token() |> encode.() |> embed(ctx, cfg)

  defp value(%ExJSON.OrderedObject{values: values}, ctx, cfg), do: ordered(values, ctx, cfg)

  defp value(%{__struct__: name} = struct, ctx, cfg) when is_atom(name),
    do: Iodata.encode_iodata(struct, {:pretty, ctx, cfg})

  defp value(map, ctx, cfg) when is_map(map), do: map(map, ctx, cfg)
  defp value([], _ctx, _cfg), do: "[]"

  defp value([{key, _} | _] = list, ctx, cfg) when is_atom(key),
    do: if(Keyword.keyword?(list), do: keyword(list, ctx, cfg), else: array(list, ctx, cfg))

  defp value(list, ctx, cfg) when is_list(list), do: array(list, ctx, cfg)
  defp value(atom, ctx, cfg) when is_atom(atom), do: atom |> Atom.to_string() |> value(ctx, cfg)
  defp value({}, _ctx, _cfg), do: "[]"

  defp value(tuple, ctx, cfg) when is_tuple(tuple),
    do: tuple |> Tuple.to_list() |> array(ctx, cfg)

  defp value(bits, _ctx, _cfg) when is_bitstring(bits),
    do: throw({:ex_json_encode_error, :invalid_bitstring})

  defp value(term, ctx, cfg), do: Iodata.encode_iodata(term, {:pretty, ctx, cfg})

  defp array([head | tail], ctx, cfg) do
    level = array_level(ctx, cfg)

    if is_binary(head) do
      [array(level, :open_str), escape(head, cfg) | after_str(tail, level, cfg)]
    else
      value = value(head, array(level, :nested), cfg)
      [array(level, :open), value | after_value(tail, level, cfg)]
    end
  end

  defp after_value([head | tail], level, cfg) when is_binary(head),
    do: [array(level, :comma_str), escape(head, cfg) | after_str(tail, level, cfg)]

  defp after_value([head | tail], level, cfg) do
    value = value(head, array(level, :nested), cfg)
    [array(level, :comma), value | after_value(tail, level, cfg)]
  end

  defp after_value([], level, _cfg), do: array(level, :close)

  # The string in front of this list has no closing quote yet.
  defp after_str([head | tail], level, cfg) when is_binary(head),
    do: [array(level, :str_comma_str), escape(head, cfg) | after_str(tail, level, cfg)]

  defp after_str([head | tail], level, cfg) do
    value = value(head, array(level, :nested), cfg)
    [array(level, :str_comma), value | after_value(tail, level, cfg)]
  end

  defp after_str([], level, _cfg), do: array(level, :str_close)

  # The order of entries and of evaluation in objects is the same as in the compact encoders, so
  # that a term with more than one error gives the same error.
  defp map(map, ctx, config(maps: :naive) = cfg), do: unordered(map, ctx, cfg)

  defp map(map, ctx, config(maps: :strict) = cfg),
    do: if(same_key_type?(map), do: unordered(map, ctx, cfg), else: strict(map, ctx, cfg))

  defp map(map, ctx, config(maps: maps) = cfg) do
    seen = if maps == :sorted_strict and not same_key_type?(map), do: %{}
    map |> :maps.to_list() |> sorted(seen, ctx, cfg)
  end

  # Entries go in front of the entries that are already encoded.
  defp unordered(map, ctx, cfg) do
    level = object_level(ctx, cfg)
    {key, value, iter} = :maps.next(:maps.iterator(map))
    unordered_rest(:maps.next(iter), last(key(key, cfg), value, level, cfg), level, cfg)
  end

  defp unordered_rest({key, value, iter}, acc, level, cfg) do
    acc = entry(key(key, cfg), value, acc, level, cfg)
    unordered_rest(:maps.next(iter), acc, level, cfg)
  end

  defp unordered_rest(:none, acc, level, _cfg), do: [object(level, :open) | acc]

  defp strict(map, ctx, cfg) do
    level = object_level(ctx, cfg)
    {key, value, iter} = :maps.next(:maps.iterator(map))
    {key, seen} = unique_key(key(key, cfg), %{})
    strict_rest(:maps.next(iter), seen, last(key, value, level, cfg), level, cfg)
  end

  defp strict_rest({key, value, iter}, seen, acc, level, cfg) do
    {key, seen} = unique_key(key(key, cfg), seen)
    strict_rest(:maps.next(iter), seen, entry(key, value, acc, level, cfg), level, cfg)
  end

  defp strict_rest(:none, _seen, acc, level, _cfg), do: [object(level, :open) | acc]

  defp keyword(list, ctx, config(maps: :sorted_naive) = cfg), do: sorted(list, nil, ctx, cfg)
  defp keyword(list, ctx, config(maps: :sorted_strict) = cfg), do: sorted(list, %{}, ctx, cfg)
  defp keyword(list, ctx, cfg), do: ordered(list, ctx, cfg)

  defp sorted(pairs, seen, ctx, cfg) do
    pairs = pairs |> Enum.map(fn {key, value} -> {raw_key(key), value} end) |> List.keysort(0)

    {pairs, _seen} =
      Enum.map_reduce(pairs, seen, fn {key, value}, seen ->
        {key, seen} = unique_key(escape(key, cfg), seen)
        {{key, value}, seen}
      end)

    pairs(pairs, ctx, cfg)
  end

  defp ordered([], _ctx, _cfg), do: "{}"

  defp ordered(pairs, ctx, config(maps: maps) = cfg) do
    pairs = Enum.map(pairs, fn {key, value} -> {key(key, cfg), value} end)
    if maps in [:strict, :sorted_strict], do: unique_keys!(pairs, %{})
    pairs(pairs, ctx, cfg)
  end

  defp pairs(pairs, ctx, cfg) do
    level = object_level(ctx, cfg)
    [object(level, :open) | pairs_rest(pairs, level, cfg)]
  end

  defp pairs_rest([{key, value}], level, cfg), do: last(key, value, level, cfg)

  defp pairs_rest([{key, value} | tail], level, cfg),
    do: entry(key, value, pairs_rest(tail, level, cfg), level, cfg)

  defp unique_keys!([{key, _value} | tail], seen) do
    {_key, seen} = unique_key(key, seen)
    unique_keys!(tail, seen)
  end

  defp unique_keys!([], _seen), do: :ok

  # `seen` holds the keys in front of this key, or nil if the keys need no check.
  defp unique_key(key, nil), do: {key, nil}

  defp unique_key(key, seen) do
    key = IO.iodata_to_binary(key)
    if is_map_key(seen, key), do: throw({:ex_json_encode_error, {:duplicate_key, key}})
    {key, Map.put(seen, key, true)}
  end

  # Different keys of one type stay different in JSON.
  defp same_key_type?(map) do
    keys = :maps.keys(map)
    binaries?(keys) or atoms?(keys)
  end

  defp binaries?([key | tail]) when is_binary(key), do: binaries?(tail)
  defp binaries?(keys), do: keys == []

  defp atoms?([key | tail]) when is_atom(key), do: atoms?(tail)
  defp atoms?(keys), do: keys == []

  @compile {:inline, entry: 5, last: 4, unique_key: 2, key: 2, raw_key: 1, escape: 2}
  defp entry(key, value, acc, level, cfg) when is_binary(value),
    do: [key, object(level, :colon_str), escape(value, cfg), object(level, :str_comma) | acc]

  defp entry(key, value, acc, level, cfg) do
    value = value(value, object(level, :nested), cfg)
    [key, object(level, :colon), value, object(level, :comma) | acc]
  end

  defp last(key, value, level, cfg) when is_binary(value),
    do: [key, object(level, :colon_str), escape(value, cfg) | object(level, :str_close)]

  defp last(key, value, level, cfg) do
    value = value(value, object(level, :nested), cfg)
    [key, object(level, :colon), value | object(level, :close)]
  end

  defp key(key, cfg), do: key |> raw_key() |> escape(cfg)

  defp raw_key(key) when is_binary(key), do: key
  defp raw_key(key) when is_atom(key), do: Atom.to_string(key)
  defp raw_key(key), do: String.Chars.to_string(key)

  defp escape(bin, config(escape: :json, cc: cc)), do: Helpers.escape_inner_json(bin, cc)
  defp escape(bin, config(escape: escape, cc: cc)), do: Options.escape(bin, escape, cc)
end
