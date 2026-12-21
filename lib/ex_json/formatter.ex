defmodule ExJSON.Formatter do
  @moduledoc """
  Pretty-printing and minimizing functions for JSON-encoded binaries and iodata.
  """

  @dialyzer :no_improper_lists

  import Record

  @type opts :: [
          {:indent, iodata()}
          | {:line_separator, iodata()}
          | {:record_separator, iodata()}
          | {:after_colon, iodata()}
        ]

  defrecordp :fmt_opts, [:indent, :line, :record, :colon]

  @doc """
  Pretty-prints JSON-encoded `input` into a binary.

  ## Options

    * `:indent` - indentation unit for nested containers (default: `"  "`).
    * `:line_separator` - newline separator inside containers (default: `"\\n"`).
    * `:record_separator` - separator between multiple top-level JSON values
      (default: the `:line_separator` value).
    * `:after_colon` - separator printed after `:` inside objects (default: `" "`).
  """
  @spec pretty_print(iodata(), opts()) :: binary()
  def pretty_print(input, opts \\ []) do
    input
    |> pretty_print_to_iodata(opts)
    |> IO.iodata_to_binary()
  end

  @doc """
  Pretty-prints JSON-encoded `input` and returns iodata.
  """
  @spec pretty_print_to_iodata(iodata(), opts()) :: iodata()
  def pretty_print_to_iodata(input, opts \\ []) do
    parsed = parse_pretty_opts!(opts)
    {output, _cont} = pp_iodata(input, [], :first, false, parsed)
    output
  end

  @doc """
  Minimizes JSON-encoded `input` into a compact binary.

  ## Options

    * `:record_separator` - separator between multiple top-level JSON values
      (default: `"\\n"`).
  """
  @spec minimize(iodata(), [{:record_separator, iodata()}]) :: binary()
  def minimize(input, opts \\ []) do
    input
    |> minimize_to_iodata(opts)
    |> IO.iodata_to_binary()
  end

  @doc """
  Minimizes JSON-encoded `input` and returns iodata.
  """
  @spec minimize_to_iodata(iodata(), [{:record_separator, iodata()}]) :: iodata()
  def minimize_to_iodata(input, opts \\ []) do
    parsed = parse_minimize_opts!(opts)
    {output, _cont} = pp_iodata(input, [], :first, false, parsed)
    output
  end

  @doc false
  def validate_pretty_opts!(opts) do
    _ = parse_pretty_opts!(opts)
    :ok
  end

  defp parse_pretty_opts!(opts) when is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "expected keyword list for pretty options, got: #{inspect(opts)}"
    end

    parse_pretty_opts(opts, "  ", "\n", nil, " ")
  end

  defp parse_pretty_opts!(opts) do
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

  defp parse_minimize_opts([], record) do
    fmt_opts(indent: "", line: "", record: record, colon: "")
  end

  for depth <- 1..16 do
    defp tab("  ", unquote(depth)), do: unquote(String.duplicate("  ", depth))
  end

  defp tab("", _depth), do: ""
  defp tab(_indent, 0), do: ""
  defp tab(indent, depth), do: List.duplicate(indent, depth)

  defp pp_iodata(<<>>, output, depth, empty, opts) do
    {output, &pp_iodata(&1, &2, depth, empty, opts)}
  end

  defp pp_iodata(<<byte, rest::binary>>, output, depth, empty, opts) do
    pp_byte(byte, rest, output, depth, empty, opts)
  end

  defp pp_iodata([], output, depth, empty, opts) do
    {output, &pp_iodata(&1, &2, depth, empty, opts)}
  end

  defp pp_iodata([byte | rest], output, depth, empty, opts) when is_integer(byte) do
    pp_byte(byte, rest, output, depth, empty, opts)
  end

  defp pp_iodata([head | tail], output, depth, empty, opts) do
    {output, cont} = pp_iodata(head, output, depth, empty, opts)
    cont.(tail, output)
  end

  defp pp_byte(byte, rest, output, depth, empty, opts) when byte in [?\s, ?\n, ?\r, ?\t] do
    pp_iodata(rest, output, depth, empty, opts)
  end

  defp pp_byte(byte, rest, output, depth, empty, opts) when byte in [?{, ?[] do
    {out, next_depth} = open_container(byte, depth, empty, opts)
    pp_iodata(rest, [output, out], next_depth, true, opts)
  end

  defp pp_byte(byte, rest, output, depth, true, opts) when byte in [?}, ?]] do
    pp_iodata(rest, [output, byte], depth - 1, false, opts)
  end

  defp pp_byte(byte, rest, output, depth, false, opts) when byte in [?}, ?]] do
    next_depth = depth - 1
    out = [fmt_opts(opts, :line), tab(fmt_opts(opts, :indent), next_depth), byte]
    pp_iodata(rest, [output, out], next_depth, false, opts)
  end

  defp pp_byte(?,, rest, output, depth, _empty, opts) do
    out = [?,, fmt_opts(opts, :line), tab(fmt_opts(opts, :indent), depth)]
    pp_iodata(rest, [output, out], depth, false, opts)
  end

  defp pp_byte(?:, rest, output, depth, empty, opts) do
    out = [?:, fmt_opts(opts, :colon)]
    pp_iodata(rest, [output, out], depth, empty, opts)
  end

  defp pp_byte(byte, rest, output, depth, empty, opts) do
    out =
      if empty do
        [fmt_opts(opts, :line), tab(fmt_opts(opts, :indent), depth), byte]
      else
        byte
      end

    if byte == ?" do
      pp_string(rest, [output, out], false, &pp_iodata(&1, &2, depth, false, opts))
    else
      pp_iodata(rest, [output, out], depth, false, opts)
    end
  end

  defp open_container(byte, :first, _empty, _opts), do: {byte, 1}
  defp open_container(byte, 0, _empty, opts), do: {[fmt_opts(opts, :record), byte], 1}

  defp open_container(byte, depth, true, opts),
    do: {[fmt_opts(opts, :line), tab(fmt_opts(opts, :indent), depth), byte], depth + 1}

  defp open_container(byte, depth, false, _opts), do: {byte, depth + 1}

  defp pp_string(<<>>, output, in_bs, cont) do
    {output, &pp_string(&1, &2, in_bs, cont)}
  end

  defp pp_string(<<byte, rest::binary>>, output, true, cont) do
    pp_string(rest, [output, byte], false, cont)
  end

  defp pp_string(binary, output, false, cont) when is_binary(binary) do
    case :binary.match(binary, ["\"", "\\"]) do
      :nomatch ->
        {[output | binary], &pp_string(&1, &2, false, cont)}

      {pos, 1} ->
        {head, tail} = :erlang.split_binary(binary, pos + 1)

        if :binary.at(binary, pos) == ?\\ do
          pp_string(tail, [output | head], true, cont)
        else
          cont.(tail, [output | head])
        end
    end
  end

  defp pp_string([], output, in_bs, cont) do
    {output, &pp_string(&1, &2, in_bs, cont)}
  end

  defp pp_string([byte | rest], output, in_bs, cont) when is_integer(byte) do
    cond do
      in_bs -> pp_string(rest, [output, byte], false, cont)
      byte == ?" -> cont.(rest, [output, byte])
      true -> pp_string(rest, [output, byte], byte == ?\\, cont)
    end
  end

  defp pp_string([head | tail], output, in_bs, cont) do
    {output, cont} = pp_string(head, output, in_bs, cont)
    cont.(tail, output)
  end
end
