defmodule ExJSON.Encoder.Options do
  @moduledoc false
  @dialyzer :no_improper_lists

  import Bitwise

  alias ExJSON.Encoder.Helpers
  alias ExJSON.Encoder.Iodata
  alias ExJSON.Formatter

  @spec encode(term(), keyword()) :: {:ok, binary()} | {:error, term()}
  def encode(term, opts) do
    {escape, maps, pretty} = parse_opts!(opts)
    {:ok, :erlang.iolist_to_binary(do_encode_iodata(term, escape, maps, pretty))}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
  end

  @spec encode!(term(), keyword()) :: binary()
  def encode!(term, opts) do
    {escape, maps, pretty} = parse_opts!(opts)
    :erlang.iolist_to_binary(do_encode_iodata(term, escape, maps, pretty))
  catch
    :throw, {:ex_json_encode_error, reason} ->
      raise ExJSON.Encoder.Error, error_info: reason
  end

  @spec encode_to_iodata(term(), keyword()) :: {:ok, iodata()} | {:error, term()}
  def encode_to_iodata(term, opts) do
    {escape, maps, pretty} = parse_opts!(opts)
    {:ok, do_encode_iodata(term, escape, maps, pretty)}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
  end

  @spec encode_to_iodata!(term(), keyword()) :: iodata()
  def encode_to_iodata!(term, opts) do
    {escape, maps, pretty} = parse_opts!(opts)
    do_encode_iodata(term, escape, maps, pretty)
  catch
    :throw, {:ex_json_encode_error, reason} ->
      raise ExJSON.Encoder.Error, error_info: reason
  end

  defp parse_opts!(opts) when is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "expected keyword list of encode options, got: #{inspect(opts)}"
    end

    parse_opts_loop(opts, :json, :naive, false)
  end

  defp parse_opts!(opts) do
    raise ArgumentError, "expected keyword list of encode options, got: #{inspect(opts)}"
  end

  defp parse_opts_loop([{:escape, mode} | rest], _escape, maps, pretty) do
    parse_opts_loop(rest, normalize_escape!(mode), maps, pretty)
  end

  defp parse_opts_loop([{:maps, mode} | rest], escape, _maps, pretty)
       when mode in [:naive, :strict] do
    parse_opts_loop(rest, escape, mode, pretty)
  end

  defp parse_opts_loop([{:maps, other} | _], _escape, _maps, _pretty) do
    raise ArgumentError, "invalid :maps option: #{inspect(other)} (expected :naive or :strict)"
  end

  defp parse_opts_loop([{:pretty, false} | rest], escape, maps, _pretty) do
    parse_opts_loop(rest, escape, maps, false)
  end

  defp parse_opts_loop([{:pretty, true} | rest], escape, maps, _pretty) do
    parse_opts_loop(rest, escape, maps, true)
  end

  defp parse_opts_loop([{:pretty, pretty_opts} | rest], escape, maps, _pretty)
       when is_list(pretty_opts) do
    Formatter.validate_pretty_opts!(pretty_opts)
    parse_opts_loop(rest, escape, maps, pretty_opts)
  end

  defp parse_opts_loop([{:pretty, other} | _], _escape, _maps, _pretty) do
    raise ArgumentError,
          "invalid :pretty option: #{inspect(other)} (expected boolean or keyword list)"
  end

  defp parse_opts_loop([{key, _} | _], _escape, _maps, _pretty) do
    raise ArgumentError, "unknown encode option: #{inspect(key)}"
  end

  defp parse_opts_loop([], escape, maps, pretty), do: {escape, maps, pretty}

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

  defp do_encode_iodata(term, :json, :naive, pretty) do
    term |> Helpers.encode_iodata_default() |> maybe_pretty(pretty)
  end

  defp do_encode_iodata(term, escape, maps, pretty) do
    term |> encode_value({escape, maps}) |> maybe_pretty(pretty)
  end

  defp maybe_pretty(io, false), do: io
  defp maybe_pretty(io, true), do: Formatter.pretty_print_to_iodata(io)
  defp maybe_pretty(io, pretty_opts), do: Formatter.pretty_print_to_iodata(io, pretty_opts)

  @doc false
  def encode_string_iodata(binary, {escape, _maps}) do
    [?", escape_inner(binary, escape), ?"]
  end

  @doc false
  def encode_key(key_bin, {escape, _maps}) do
    [?", escape_inner(key_bin, escape), ?"]
  end

  @doc false
  def encode_value("", _cfg), do: "\"\""

  def encode_value(binary, {escape, _maps}) when is_binary(binary) do
    [?", escape_inner(binary, escape), ?"]
  end

  def encode_value(number, _cfg) when is_integer(number), do: Integer.to_string(number)
  def encode_value(nil, _cfg), do: "null"
  def encode_value(true, _cfg), do: "true"
  def encode_value(false, _cfg), do: "false"

  def encode_value(number, _cfg) when is_float(number),
    do: :erlang.float_to_binary(number, [:short])

  def encode_value(map, _cfg) when is_map(map) and not is_struct(map) and map_size(map) == 0,
    do: "{}"

  def encode_value(map, {_escape, :naive} = cfg) when is_map(map) and not is_struct(map) do
    encode_map_naive(:maps.next(:maps.iterator(map)), cfg, [?}])
  end

  def encode_value(map, {_escape, :strict} = cfg) when is_map(map) and not is_struct(map) do
    encode_pairs_strict(:maps.to_list(map), cfg)
  end

  def encode_value([], _cfg), do: "[]"

  def encode_value([{key, _} | _] = list, cfg) when is_atom(key) do
    if keyword_list?(list) do
      encode_pairs(list, cfg)
    else
      encode_array(list, cfg)
    end
  end

  def encode_value([head | tail], cfg) do
    [?[, encode_value(head, cfg) | encode_array_rest(tail, cfg)]
  end

  def encode_value(atom, {escape, _maps}) when is_atom(atom) do
    [?", escape_inner(Atom.to_string(atom), escape), ?"]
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

  @doc false
  def encode_pairs([], _cfg), do: "{}"
  def encode_pairs(pairs, {_escape, :naive} = cfg), do: encode_pairs_naive(pairs, cfg)
  def encode_pairs(pairs, {_escape, :strict} = cfg), do: encode_pairs_strict(pairs, cfg)

  defp encode_map_naive({key, value, iter}, {escape, _maps} = cfg, acc) do
    k_io = encode_obj_key(key, escape, cfg)
    v_io = encode_value(value, cfg)

    case :maps.next(iter) do
      :none -> [?{, k_io, ?:, v_io | acc]
      next -> encode_map_naive(next, cfg, [?,, k_io, ?:, v_io | acc])
    end
  end

  defp encode_pairs_naive([{key, value} | tail], {escape, _maps} = cfg) do
    [
      ?{,
      encode_obj_key(key, escape, cfg),
      ?:,
      encode_value(value, cfg) | encode_pairs_rest(tail, cfg)
    ]
  end

  defp encode_pairs_rest([], _cfg), do: [?}]

  defp encode_pairs_rest([{key, value} | tail], {escape, _maps} = cfg) do
    [
      ?,,
      encode_obj_key(key, escape, cfg),
      ?:,
      encode_value(value, cfg) | encode_pairs_rest(tail, cfg)
    ]
  end

  defp encode_pairs_strict([{key, value} | tail], {escape, _maps} = cfg) do
    {k_io, strict_id, _dup_name} = encode_strict_key(key, escape, cfg)
    visited = %{strict_id => true}

    [
      ?{,
      k_io,
      ?:,
      encode_value(value, cfg) | encode_pairs_strict_rest(tail, cfg, visited)
    ]
  end

  defp encode_pairs_strict_rest([], _cfg, _visited), do: [?}]

  defp encode_pairs_strict_rest([{key, value} | tail], {escape, _maps} = cfg, visited) do
    {k_io, strict_id, dup_name} = encode_strict_key(key, escape, cfg)

    case visited do
      %{^strict_id => _} ->
        throw({:ex_json_encode_error, {:duplicate_key, dup_name}})

      _ ->
        next_visited = Map.put(visited, strict_id, true)

        [
          ?,,
          k_io,
          ?:,
          encode_value(value, cfg) | encode_pairs_strict_rest(tail, cfg, next_visited)
        ]
    end
  end

  defp encode_obj_key(key, escape, _cfg) when is_binary(key),
    do: [?", escape_inner(key, escape), ?"]

  defp encode_obj_key(key, escape, _cfg) when is_atom(key) and key not in [nil, true, false] do
    [?", escape_inner(Atom.to_string(key), escape), ?"]
  end

  defp encode_obj_key(key, _escape, cfg), do: encode_value(key, cfg)

  defp encode_strict_key(key, escape, _cfg) when is_binary(key) do
    escaped = :erlang.iolist_to_binary(escape_inner(key, escape))
    {[?", escaped, ?"], {:str, escaped}, escaped}
  end

  defp encode_strict_key(key, escape, _cfg) when is_atom(key) and key not in [nil, true, false] do
    escaped = :erlang.iolist_to_binary(escape_inner(Atom.to_string(key), escape))
    {[?", escaped, ?"], {:str, escaped}, escaped}
  end

  defp encode_strict_key(key, _escape, cfg) do
    encoded = :erlang.iolist_to_binary(encode_value(key, cfg))
    {encoded, {:raw, encoded}, encoded}
  end

  defp encode_array([head | tail], cfg),
    do: [?[, encode_value(head, cfg) | encode_array_rest(tail, cfg)]

  defp encode_array_rest([], _cfg), do: [?]]

  defp encode_array_rest([head | tail], cfg),
    do: [?,, encode_value(head, cfg) | encode_array_rest(tail, cfg)]

  defp encode_tuple_rest(_tuple, idx, size, _cfg) when idx == size, do: [?]]

  defp encode_tuple_rest(tuple, idx, size, cfg) do
    [?,, encode_value(elem(tuple, idx), cfg) | encode_tuple_rest(tuple, idx + 1, size, cfg)]
  end

  defp keyword_list?([{key, _} | tail]) when is_atom(key), do: keyword_list?(tail)
  defp keyword_list?([]), do: true
  defp keyword_list?(_), do: false

  # String escaping per mode with strict UTF-8 validation.
  defp escape_inner(bin, :json), do: Helpers.escape_inner_json(bin)
  defp escape_inner(bin, :html_safe), do: escape_html(bin, bin, 0, 0)
  defp escape_inner(bin, :javascript_safe), do: escape_js(bin, bin, 0, 0)
  defp escape_inner(bin, :unicode_safe), do: escape_unicode(bin, bin, 0, 0)

  defp escape_html(<<c, rest::binary>>, orig, s, l)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\ and c != ?/ and c != ?<,
       do: escape_html(rest, orig, s, l + 1)

  defp escape_html(<<c, rest::binary>>, orig, s, l) when c < 0x80 do
    esc = escape_html_ascii(c)
    emit_esc(orig, s, l, esc, escape_html(rest, orig, s + l + 1, 0))
  end

  defp escape_html(<<0x2028::utf8, rest::binary>>, orig, s, l),
    do: emit_esc(orig, s, l, "\\u2028", escape_html(rest, orig, s + l + 3, 0))

  defp escape_html(<<0x2029::utf8, rest::binary>>, orig, s, l),
    do: emit_esc(orig, s, l, "\\u2029", escape_html(rest, orig, s + l + 3, 0))

  defp escape_html(<<cp::utf8, rest::binary>>, orig, s, l),
    do: escape_html(rest, orig, s, l + utf8_len(cp))

  defp escape_html(<<>>, orig, 0, _l), do: orig
  defp escape_html(<<>>, _orig, _s, 0), do: []
  defp escape_html(<<>>, orig, s, l), do: binary_part(orig, s, l)
  defp escape_html(_, _orig, _s, _l), do: throw({:ex_json_encode_error, :invalid_utf8})

  defp escape_js(<<c, rest::binary>>, orig, s, l)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: escape_js(rest, orig, s, l + 1)

  defp escape_js(<<c, rest::binary>>, orig, s, l) when c < 0x80 do
    esc = escape_json_ascii(c)
    emit_esc(orig, s, l, esc, escape_js(rest, orig, s + l + 1, 0))
  end

  defp escape_js(<<0x2028::utf8, rest::binary>>, orig, s, l),
    do: emit_esc(orig, s, l, "\\u2028", escape_js(rest, orig, s + l + 3, 0))

  defp escape_js(<<0x2029::utf8, rest::binary>>, orig, s, l),
    do: emit_esc(orig, s, l, "\\u2029", escape_js(rest, orig, s + l + 3, 0))

  defp escape_js(<<cp::utf8, rest::binary>>, orig, s, l),
    do: escape_js(rest, orig, s, l + utf8_len(cp))

  defp escape_js(<<>>, orig, 0, _l), do: orig
  defp escape_js(<<>>, _orig, _s, 0), do: []
  defp escape_js(<<>>, orig, s, l), do: binary_part(orig, s, l)
  defp escape_js(_, _orig, _s, _l), do: throw({:ex_json_encode_error, :invalid_utf8})

  defp escape_unicode(<<c, rest::binary>>, orig, s, l)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: escape_unicode(rest, orig, s, l + 1)

  defp escape_unicode(<<c, rest::binary>>, orig, s, l) when c < 0x80 do
    esc = escape_json_ascii(c)
    emit_esc(orig, s, l, esc, escape_unicode(rest, orig, s + l + 1, 0))
  end

  defp escape_unicode(<<cp::utf8, rest::binary>>, orig, s, l) do
    esc = encode_unicode_escape(cp)
    emit_esc(orig, s, l, esc, escape_unicode(rest, orig, s + l + utf8_len(cp), 0))
  end

  defp escape_unicode(<<>>, orig, 0, _l), do: orig
  defp escape_unicode(<<>>, _orig, _s, 0), do: []
  defp escape_unicode(<<>>, orig, s, l), do: binary_part(orig, s, l)
  defp escape_unicode(_, _orig, _s, _l), do: throw({:ex_json_encode_error, :invalid_utf8})

  defp emit_esc(_orig, _s, 0, esc, tail), do: [esc | tail]
  defp emit_esc(orig, s, l, esc, tail), do: [binary_part(orig, s, l), esc | tail]

  defp utf8_len(cp) when cp <= 0x7FF, do: 2
  defp utf8_len(cp) when cp <= 0xFFFF, do: 3
  defp utf8_len(_cp), do: 4

  defp encode_unicode_escape(cp) when cp <= 0xFF, do: ["\\u00" | Integer.to_string(cp, 16)]
  defp encode_unicode_escape(cp) when cp <= 0xFFF, do: ["\\u0" | Integer.to_string(cp, 16)]
  defp encode_unicode_escape(cp) when cp <= 0xFFFF, do: ["\\u" | Integer.to_string(cp, 16)]

  defp encode_unicode_escape(cp) do
    adj = cp - 0x10000
    hi = Integer.to_string(0x800 ||| adj >>> 10, 16)
    lo = Integer.to_string(0xC00 ||| (adj &&& 0x3FF), 16)
    ["\\uD", hi, "\\uD" | lo]
  end

  defp escape_html_ascii(?/), do: "\\/"
  defp escape_html_ascii(?<), do: "\\u003C"
  defp escape_html_ascii(c), do: escape_json_ascii(c)

  defp escape_json_ascii(?"), do: "\\\""
  defp escape_json_ascii(?\\), do: "\\\\"
  defp escape_json_ascii(?\b), do: "\\b"
  defp escape_json_ascii(?\f), do: "\\f"
  defp escape_json_ascii(?\n), do: "\\n"
  defp escape_json_ascii(?\r), do: "\\r"
  defp escape_json_ascii(?\t), do: "\\t"

  for c <- 0x00..0x1F, c not in [?\b, ?\f, ?\n, ?\r, ?\t] do
    hex = "\\u" <> String.pad_leading(Integer.to_string(c, 16), 4, "0")
    defp escape_json_ascii(unquote(c)), do: unquote(hex)
  end
end
