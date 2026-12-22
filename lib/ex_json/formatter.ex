defmodule ExJSON.Formatter do
  @moduledoc """
  Pretty-printing and minimizing functions for JSON-encoded binaries and iodata.
  """

  @dialyzer :no_improper_lists

  import Bitwise
  import Record

  @type opts :: [
          {:indent, iodata()}
          | {:line_separator, iodata()}
          | {:record_separator, iodata()}
          | {:after_colon, iodata()}
        ]

  defrecordp :fmt_opts, [:indent, :line, :record, :colon]

  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C

  @nl_indent List.to_tuple(for d <- 0..16, do: "\n" <> String.duplicate("  ", d))
  @comma_nl_indent List.to_tuple(for d <- 0..16, do: ",\n" <> String.duplicate("  ", d))
  @nl_indent_open_brace List.to_tuple(
                          for d <- 0..16, do: "\n" <> String.duplicate("  ", d) <> "{"
                        )
  @nl_indent_open_bracket List.to_tuple(
                            for d <- 0..16, do: "\n" <> String.duplicate("  ", d) <> "["
                          )
  @nl_indent_close_brace List.to_tuple(
                           for d <- 0..16, do: "\n" <> String.duplicate("  ", d) <> "}"
                         )
  @nl_indent_close_bracket List.to_tuple(
                             for d <- 0..16, do: "\n" <> String.duplicate("  ", d) <> "]"
                           )

  @doc """
  Pretty-prints JSON-encoded `input` into a binary.

  ## Options

    * `:indent` - indentation unit for nested containers (default: `"  "`).
    * `:line_separator` - newline separator inside containers (default: `"\\n"`).
    * `:record_separator` - separator between multiple top-level JSON values
      (default: the `:line_separator` value).
    * `:after_colon` - separator printed after `:` inside objects (default: `" "`).

  ## Examples

      iex> ExJSON.Formatter.pretty_print(~S({"a":1,"b":[2,3]}))
      "{\\n  \\"a\\": 1,\\n  \\"b\\": [\\n    2,\\n    3\\n  ]\\n}"

  """
  @spec pretty_print(iodata(), opts()) :: binary()
  def pretty_print(input, opts \\ []) do
    input
    |> pretty_print_to_iodata(opts)
    |> :erlang.iolist_to_binary()
  end

  @doc """
  Pretty-prints JSON-encoded `input` and returns iodata.
  """
  @spec pretty_print_to_iodata(iodata(), opts()) :: iodata()
  def pretty_print_to_iodata(input, opts \\ []) do
    pretty_nested_to_iodata(input, 0, parse_pretty_opts!(opts))
  end

  @doc false
  def pretty_nested_to_iodata(input, depth, parsed) do
    bin = to_bin(input)
    depth = if depth == 0, do: :first, else: depth

    case parsed do
      fmt_opts(indent: "  ", line: "\n", record: rec, colon: " ") ->
        pp_default(bin, bin, 0, depth, false, rec)

      _ ->
        pp_custom(bin, bin, 0, depth, false, parsed)
    end
  end

  @doc """
  Minimizes JSON-encoded `input` into a compact binary.

  ## Options

    * `:record_separator` - separator between multiple top-level JSON values
      (default: `"\\n"`).

  ## Examples

      iex> ExJSON.Formatter.minimize("{\\n  \\"a\\": 1,\\n  \\"b\\": [2, 3]\\n}")
      ~S({"a":1,"b":[2,3]})

  """
  @spec minimize(iodata(), [{:record_separator, iodata()}]) :: binary()
  def minimize(input, opts \\ []) do
    input
    |> minimize_to_iodata(opts)
    |> :erlang.iolist_to_binary()
  end

  @doc """
  Minimizes JSON-encoded `input` and returns iodata.
  """
  @spec minimize_to_iodata(iodata(), [{:record_separator, iodata()}]) :: iodata()
  def minimize_to_iodata(input, opts \\ []) do
    record = parse_minimize_opts!(opts)
    bin = to_bin(input)
    min_scan(bin, bin, 0, 0, :first, record)
  end

  @doc false
  def separators(fmt_opts(indent: indent, line: line, colon: colon)), do: {indent, line, colon}

  defp to_bin(input) when is_binary(input), do: input
  defp to_bin(input), do: :erlang.iolist_to_binary(input)

  @doc false
  def parse_pretty_opts!(opts) when is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "expected keyword list for pretty options, got: #{inspect(opts)}"
    end

    parse_pretty_opts(opts, "  ", "\n", nil, " ")
  end

  def parse_pretty_opts!(opts) do
    raise ArgumentError, "expected keyword list for pretty options, got: #{inspect(opts)}"
  end

  defp parse_pretty_opts([{option, value} | rest], indent, line, record, colon) do
    bin = IO.iodata_to_binary(value)

    case option do
      :indent -> parse_pretty_opts(rest, bin, line, record, colon)
      :line_separator -> parse_pretty_opts(rest, indent, bin, record || bin, colon)
      :record_separator -> parse_pretty_opts(rest, indent, line, bin, colon)
      :after_colon -> parse_pretty_opts(rest, indent, line, record, bin)
      other -> raise ArgumentError, "unknown pretty option: #{inspect(other)}"
    end
  end

  defp parse_pretty_opts([], indent, line, record, colon) do
    fmt_opts(indent: indent, line: line, record: record || line, colon: colon)
  end

  defp parse_minimize_opts!(opts) when is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "expected keyword list for minimize options, got: #{inspect(opts)}"
    end

    parse_minimize_opts(opts, "\n")
  end

  defp parse_minimize_opts!(opts) do
    raise ArgumentError, "expected keyword list for minimize options, got: #{inspect(opts)}"
  end

  defp parse_minimize_opts([{:record_separator, value} | rest], _record) do
    parse_minimize_opts(rest, IO.iodata_to_binary(value))
  end

  defp parse_minimize_opts([{other, _} | _], _record) do
    raise ArgumentError, "unknown minimize option: #{inspect(other)}"
  end

  defp parse_minimize_opts([], record), do: record

  # Default pretty-printer ("  ", "\n", " "): zero-closure forward iodata with precomputed literals.
  defp pp_default(<<>>, _orig, _pos, _depth, _empty, _rec), do: []

  defp pp_default(<<?", rest::binary>>, orig, pos, :first, _empty, rec) do
    {after_str, next_pos} = skip_str(rest, pos + 1)
    str_bin = binary_part(orig, pos, next_pos - pos)
    [str_bin | pp_default(after_str, orig, next_pos, 0, false, rec)]
  end

  defp pp_default(<<?", rest::binary>>, orig, pos, 0, _empty, rec) do
    {after_str, next_pos} = skip_str(rest, pos + 1)
    str_bin = binary_part(orig, pos, next_pos - pos)
    [rec, str_bin | pp_default(after_str, orig, next_pos, 0, false, rec)]
  end

  defp pp_default(<<?", rest::binary>>, orig, pos, depth, empty, rec) do
    {after_str, next_pos} = skip_str(rest, pos + 1)
    str_bin = binary_part(orig, pos, next_pos - pos)

    if empty do
      [nl_ind(depth), str_bin | pp_default(after_str, orig, next_pos, depth, false, rec)]
    else
      [str_bin | pp_default(after_str, orig, next_pos, depth, false, rec)]
    end
  end

  defp pp_default(<<?:, rest::binary>>, orig, pos, depth, empty, rec) do
    [": " | pp_default(rest, orig, pos + 1, depth, empty, rec)]
  end

  defp pp_default(<<?,, rest::binary>>, orig, pos, depth, _empty, rec) do
    [comma_nl_ind(depth) | pp_default(rest, orig, pos + 1, depth, false, rec)]
  end

  defp pp_default(<<?{, rest::binary>>, orig, pos, :first, _empty, rec) do
    [?{ | pp_default(rest, orig, pos + 1, 1, true, rec)]
  end

  defp pp_default(<<?{, rest::binary>>, orig, pos, 0, _empty, rec) do
    [rec, ?{ | pp_default(rest, orig, pos + 1, 1, true, rec)]
  end

  defp pp_default(<<?{, rest::binary>>, orig, pos, depth, true, rec) do
    [nl_ind_open_brace(depth) | pp_default(rest, orig, pos + 1, depth + 1, true, rec)]
  end

  defp pp_default(<<?{, rest::binary>>, orig, pos, depth, false, rec) do
    [?{ | pp_default(rest, orig, pos + 1, depth + 1, true, rec)]
  end

  defp pp_default(<<?[, rest::binary>>, orig, pos, :first, _empty, rec) do
    [?[ | pp_default(rest, orig, pos + 1, 1, true, rec)]
  end

  defp pp_default(<<?[, rest::binary>>, orig, pos, 0, _empty, rec) do
    [rec, ?[ | pp_default(rest, orig, pos + 1, 1, true, rec)]
  end

  defp pp_default(<<?[, rest::binary>>, orig, pos, depth, true, rec) do
    [nl_ind_open_bracket(depth) | pp_default(rest, orig, pos + 1, depth + 1, true, rec)]
  end

  defp pp_default(<<?[, rest::binary>>, orig, pos, depth, false, rec) do
    [?[ | pp_default(rest, orig, pos + 1, depth + 1, true, rec)]
  end

  defp pp_default(<<?}, rest::binary>>, orig, pos, depth, true, rec) do
    [?} | pp_default(rest, orig, pos + 1, depth - 1, false, rec)]
  end

  defp pp_default(<<?}, rest::binary>>, orig, pos, depth, false, rec) do
    next_depth = depth - 1
    [nl_ind_close_brace(next_depth) | pp_default(rest, orig, pos + 1, next_depth, false, rec)]
  end

  defp pp_default(<<?], rest::binary>>, orig, pos, depth, true, rec) do
    [?] | pp_default(rest, orig, pos + 1, depth - 1, false, rec)]
  end

  defp pp_default(<<?], rest::binary>>, orig, pos, depth, false, rec) do
    next_depth = depth - 1
    [nl_ind_close_bracket(next_depth) | pp_default(rest, orig, pos + 1, next_depth, false, rec)]
  end

  defp pp_default(<<"        ", rest::binary>>, orig, pos, depth, empty, rec) do
    pp_default(rest, orig, pos + 8, depth, empty, rec)
  end

  defp pp_default(<<"    ", rest::binary>>, orig, pos, depth, empty, rec) do
    pp_default(rest, orig, pos + 4, depth, empty, rec)
  end

  defp pp_default(<<"  ", rest::binary>>, orig, pos, depth, empty, rec) do
    pp_default(rest, orig, pos + 2, depth, empty, rec)
  end

  defp pp_default(<<ws, rest::binary>>, orig, pos, depth, empty, rec)
       when ws in [?\s, ?\n, ?\r, ?\t] do
    pp_default(rest, orig, pos + 1, depth, empty, rec)
  end

  defp pp_default(<<_, rest::binary>>, orig, pos, :first, _empty, rec) do
    {after_tok, next_pos} = skip_atom(rest, pos + 1)
    tok_bin = binary_part(orig, pos, next_pos - pos)
    [tok_bin | pp_default(after_tok, orig, next_pos, 0, false, rec)]
  end

  defp pp_default(<<_, rest::binary>>, orig, pos, 0, _empty, rec) do
    {after_tok, next_pos} = skip_atom(rest, pos + 1)
    tok_bin = binary_part(orig, pos, next_pos - pos)
    [rec, tok_bin | pp_default(after_tok, orig, next_pos, 0, false, rec)]
  end

  defp pp_default(<<_, rest::binary>>, orig, pos, depth, empty, rec) do
    {after_tok, next_pos} = skip_atom(rest, pos + 1)
    tok_bin = binary_part(orig, pos, next_pos - pos)

    if empty do
      [nl_ind(depth), tok_bin | pp_default(after_tok, orig, next_pos, depth, false, rec)]
    else
      [tok_bin | pp_default(after_tok, orig, next_pos, depth, false, rec)]
    end
  end

  # Custom pretty-printer supporting arbitrary :indent, :line_separator, :record_separator, :after_colon.
  defp pp_custom(<<>>, _orig, _pos, _depth, _empty, _opts), do: []

  defp pp_custom(<<?", rest::binary>>, orig, pos, :first, _empty, opts) do
    {after_str, next_pos} = skip_str(rest, pos + 1)
    str_bin = binary_part(orig, pos, next_pos - pos)
    [str_bin | pp_custom(after_str, orig, next_pos, 0, false, opts)]
  end

  defp pp_custom(<<?", rest::binary>>, orig, pos, 0, _empty, opts) do
    {after_str, next_pos} = skip_str(rest, pos + 1)
    str_bin = binary_part(orig, pos, next_pos - pos)
    [fmt_opts(opts, :record), str_bin | pp_custom(after_str, orig, next_pos, 0, false, opts)]
  end

  defp pp_custom(<<?", rest::binary>>, orig, pos, depth, empty, opts) do
    {after_str, next_pos} = skip_str(rest, pos + 1)
    str_bin = binary_part(orig, pos, next_pos - pos)

    if empty do
      [
        fmt_opts(opts, :line),
        tab(fmt_opts(opts, :indent), depth),
        str_bin
        | pp_custom(after_str, orig, next_pos, depth, false, opts)
      ]
    else
      [str_bin | pp_custom(after_str, orig, next_pos, depth, false, opts)]
    end
  end

  defp pp_custom(<<?:, rest::binary>>, orig, pos, depth, empty, opts) do
    [?:, fmt_opts(opts, :colon) | pp_custom(rest, orig, pos + 1, depth, empty, opts)]
  end

  defp pp_custom(<<?,, rest::binary>>, orig, pos, depth, _empty, opts) do
    [
      ?,,
      fmt_opts(opts, :line),
      tab(fmt_opts(opts, :indent), depth)
      | pp_custom(rest, orig, pos + 1, depth, false, opts)
    ]
  end

  defp pp_custom(<<byte, rest::binary>>, orig, pos, depth, empty, opts) when byte in [?{, ?[] do
    case depth do
      :first ->
        [byte | pp_custom(rest, orig, pos + 1, 1, true, opts)]

      0 ->
        [fmt_opts(opts, :record), byte | pp_custom(rest, orig, pos + 1, 1, true, opts)]

      _ when empty ->
        [
          fmt_opts(opts, :line),
          tab(fmt_opts(opts, :indent), depth),
          byte
          | pp_custom(rest, orig, pos + 1, depth + 1, true, opts)
        ]

      _ ->
        [byte | pp_custom(rest, orig, pos + 1, depth + 1, true, opts)]
    end
  end

  defp pp_custom(<<byte, rest::binary>>, orig, pos, depth, true, opts) when byte in [?}, ?]] do
    [byte | pp_custom(rest, orig, pos + 1, depth - 1, false, opts)]
  end

  defp pp_custom(<<byte, rest::binary>>, orig, pos, depth, false, opts) when byte in [?}, ?]] do
    next_depth = depth - 1

    [
      fmt_opts(opts, :line),
      tab(fmt_opts(opts, :indent), next_depth),
      byte
      | pp_custom(rest, orig, pos + 1, next_depth, false, opts)
    ]
  end

  defp pp_custom(<<"    ", rest::binary>>, orig, pos, depth, empty, opts) do
    pp_custom(rest, orig, pos + 4, depth, empty, opts)
  end

  defp pp_custom(<<ws, rest::binary>>, orig, pos, depth, empty, opts)
       when ws in [?\s, ?\n, ?\r, ?\t] do
    pp_custom(rest, orig, pos + 1, depth, empty, opts)
  end

  defp pp_custom(<<_, rest::binary>>, orig, pos, :first, _empty, opts) do
    {after_tok, next_pos} = skip_atom(rest, pos + 1)
    tok_bin = binary_part(orig, pos, next_pos - pos)
    [tok_bin | pp_custom(after_tok, orig, next_pos, 0, false, opts)]
  end

  defp pp_custom(<<_, rest::binary>>, orig, pos, 0, _empty, opts) do
    {after_tok, next_pos} = skip_atom(rest, pos + 1)
    tok_bin = binary_part(orig, pos, next_pos - pos)
    [fmt_opts(opts, :record), tok_bin | pp_custom(after_tok, orig, next_pos, 0, false, opts)]
  end

  defp pp_custom(<<_, rest::binary>>, orig, pos, depth, empty, opts) do
    {after_tok, next_pos} = skip_atom(rest, pos + 1)
    tok_bin = binary_part(orig, pos, next_pos - pos)

    if empty do
      [
        fmt_opts(opts, :line),
        tab(fmt_opts(opts, :indent), depth),
        tok_bin
        | pp_custom(after_tok, orig, next_pos, depth, false, opts)
      ]
    else
      [tok_bin | pp_custom(after_tok, orig, next_pos, depth, false, opts)]
    end
  end

  # Minimizer: keeps contiguous non-whitespace runs intact as single slices.
  defp min_scan(<<>>, orig, 0, _len, _depth, _rec), do: orig
  defp min_scan(<<>>, _orig, _start, 0, _depth, _rec), do: []
  defp min_scan(<<>>, orig, start, len, _depth, _rec), do: binary_part(orig, start, len)

  defp min_scan(<<?", rest::binary>>, orig, start, len, :first, rec) do
    {after_str, next_pos} = skip_str(rest, start + len + 1)
    min_scan(after_str, orig, start, next_pos - start, 0, rec)
  end

  defp min_scan(<<?", rest::binary>>, orig, start, len, 0, rec) do
    next_start = start + len
    {after_str, next_pos} = skip_str(rest, next_start + 1)
    min_emit_rec(orig, start, len, rec, after_str, next_start, next_pos - next_start, 0)
  end

  defp min_scan(<<?", rest::binary>>, orig, start, len, depth, rec) do
    {after_str, next_pos} = skip_str(rest, start + len + 1)
    min_scan(after_str, orig, start, next_pos - start, depth, rec)
  end

  defp min_scan(<<byte, rest::binary>>, orig, start, len, :first, rec) when byte in [?{, ?[] do
    min_scan(rest, orig, start, len + 1, 1, rec)
  end

  defp min_scan(<<byte, rest::binary>>, orig, start, len, 0, rec) when byte in [?{, ?[] do
    min_emit_rec(orig, start, len, rec, rest, start + len, 1, 1)
  end

  defp min_scan(<<byte, rest::binary>>, orig, start, len, depth, rec) when byte in [?{, ?[] do
    min_scan(rest, orig, start, len + 1, depth + 1, rec)
  end

  defp min_scan(<<byte, rest::binary>>, orig, start, len, depth, rec) when byte in [?}, ?]] do
    min_scan(rest, orig, start, len + 1, depth - 1, rec)
  end

  defp min_scan(<<ws, rest::binary>>, orig, start, len, depth, rec)
       when ws in [?\s, ?\n, ?\r, ?\t] do
    {after_ws, next_pos} = skip_ws(rest, start + len + 1)

    if len == 0 do
      min_scan(after_ws, orig, next_pos, 0, depth, rec)
    else
      [binary_part(orig, start, len) | min_scan(after_ws, orig, next_pos, 0, depth, rec)]
    end
  end

  defp min_scan(<<_, rest::binary>>, orig, start, len, :first, rec) do
    {after_tok, next_pos} = skip_atom(rest, start + len + 1)
    min_scan(after_tok, orig, start, next_pos - start, 0, rec)
  end

  defp min_scan(<<_, rest::binary>>, orig, start, len, 0, rec) do
    next_start = start + len
    {after_tok, next_pos} = skip_atom(rest, next_start + 1)
    min_emit_rec(orig, start, len, rec, after_tok, next_start, next_pos - next_start, 0)
  end

  defp min_scan(<<_, rest::binary>>, orig, start, len, depth, rec) do
    min_scan(rest, orig, start, len + 1, depth, rec)
  end

  defp min_emit_rec(orig, _start, 0, rec, rest, next_start, next_len, next_depth) do
    [rec | min_scan(rest, orig, next_start, next_len, next_depth, rec)]
  end

  defp min_emit_rec(orig, start, len, rec, rest, next_start, next_len, next_depth) do
    [
      binary_part(orig, start, len),
      rec
      | min_scan(rest, orig, next_start, next_len, next_depth, rec)
    ]
  end

  # Borrow-free 7-byte SWAR string skipper (handles all 256 byte values including UTF-8).
  defp skip_str(<<w::56, rest::binary>> = bin, pos) do
    xq = bxor(w, @quot7)
    xb = bxor(w, @bslh7)

    if ((xq ||| (xq &&& @low7) + @low7) &&& (xb ||| (xb &&& @low7) + @low7) &&& @high7) == @high7 do
      skip_str(rest, pos + 7)
    else
      skip_str_byte(bin, pos)
    end
  end

  defp skip_str(bin, pos), do: skip_str_byte(bin, pos)

  defp skip_str_byte(<<?", rest::binary>>, pos), do: {rest, pos + 1}
  defp skip_str_byte(<<?\\, _, rest::binary>>, pos), do: skip_str(rest, pos + 2)
  defp skip_str_byte(<<_, rest::binary>>, pos), do: skip_str_byte(rest, pos + 1)
  defp skip_str_byte(<<>>, pos), do: {<<>>, pos}

  defp skip_atom(<<c, rest::binary>>, pos)
       when c not in [?\s, ?\n, ?\r, ?\t, ?,, ?:, ?{, ?}, ?[, ?], ?"] do
    skip_atom(rest, pos + 1)
  end

  defp skip_atom(rest, pos), do: {rest, pos}

  defp skip_ws(<<"\n        ", rest::binary>>, pos), do: skip_ws(rest, pos + 9)
  defp skip_ws(<<"\n    ", rest::binary>>, pos), do: skip_ws(rest, pos + 5)
  defp skip_ws(<<"\n  ", rest::binary>>, pos), do: skip_ws(rest, pos + 3)
  defp skip_ws(<<"        ", rest::binary>>, pos), do: skip_ws(rest, pos + 8)
  defp skip_ws(<<"    ", rest::binary>>, pos), do: skip_ws(rest, pos + 4)
  defp skip_ws(<<"  ", rest::binary>>, pos), do: skip_ws(rest, pos + 2)

  defp skip_ws(<<ws, rest::binary>>, pos) when ws in [?\s, ?\n, ?\r, ?\t],
    do: skip_ws(rest, pos + 1)

  defp skip_ws(rest, pos), do: {rest, pos}

  @compile {:inline,
            nl_ind: 1,
            comma_nl_ind: 1,
            nl_ind_open_brace: 1,
            nl_ind_open_bracket: 1,
            nl_ind_close_brace: 1,
            nl_ind_close_bracket: 1}
  defp nl_ind(d) when d <= 16, do: elem(@nl_indent, d)
  defp nl_ind(d), do: ["\n" | List.duplicate("  ", d)]

  defp comma_nl_ind(d) when d <= 16, do: elem(@comma_nl_indent, d)
  defp comma_nl_ind(d), do: [",\n" | List.duplicate("  ", d)]

  defp nl_ind_open_brace(d) when d <= 16, do: elem(@nl_indent_open_brace, d)
  defp nl_ind_open_brace(d), do: ["\n", List.duplicate("  ", d), ?{]

  defp nl_ind_open_bracket(d) when d <= 16, do: elem(@nl_indent_open_bracket, d)
  defp nl_ind_open_bracket(d), do: ["\n", List.duplicate("  ", d), ?[]

  defp nl_ind_close_brace(d) when d <= 16, do: elem(@nl_indent_close_brace, d)
  defp nl_ind_close_brace(d), do: ["\n", List.duplicate("  ", d), ?}]

  defp nl_ind_close_bracket(d) when d <= 16, do: elem(@nl_indent_close_bracket, d)
  defp nl_ind_close_bracket(d), do: ["\n", List.duplicate("  ", d), ?]]

  defp tab("", _depth), do: ""
  defp tab(_indent, 0), do: ""
  defp tab(indent, depth), do: List.duplicate(indent, depth)
end
