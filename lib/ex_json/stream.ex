defmodule ExJSON.Stream do
  @moduledoc """
  Lazy streaming and NDJSON (JSON Lines) decoder over arbitrary binary or iodata chunks.

  Handles JSON values split across arbitrary chunk boundaries (including mid-UTF-8 sequences,
  mid-escapes, mid-numbers, and deeply nested containers), concatenated JSON values
  (`{"a":1}{"b":2}`), and newline-delimited JSON (`File.stream!(path, :line)` or
  `File.stream!(path, 64_000)`).

  Accepts all `ExJSON.decode/2` options (`:keys`, `:strings`, `:objects`, `:floats`,
  `:duplicate_keys`, and `:max_depth`). When `:max_depth` is set, nesting depth is enforced
  incrementally during framing so adversarial streams fail immediately without buffering the
  remaining input.

  ## Examples

      iex> ["{\\"a\\":", "1}\\n{\\"b\\":2}\\n"] |> ExJSON.Stream.decode!() |> Enum.to_list()
      [%{"a" => 1}, %{"b" => 2}]

      iex> ExJSON.Stream.decode_many!(~S({"a":1}{"b":2}[3]))
      [%{"a" => 1}, %{"b" => 2}, [3]]

  """

  alias ExJSON.Decoder.Error, as: DecoderError
  alias ExJSON.Decoder.UnexpectedEndOfBufferError
  alias ExJSON.Decoder.UnexpectedTokenError
  alias ExJSON.Parser
  alias ExJSON.Parser.Options, as: DecodeOptions

  @doc """
  Returns a lazy stream yielding `{:ok, value}` for each complete JSON value decoded from
  `enum` of binary or iodata chunks.

  On invalid or truncated JSON, yields `{:error, reason}` once and halts the stream.
  Raises `ArgumentError` eagerly if `opts` are invalid.

  ## Examples

      iex> ["1\\n2\\n"] |> ExJSON.Stream.decode() |> Enum.to_list()
      [{:ok, 1}, {:ok, 2}]

  """
  @spec decode(Enumerable.t(), [ExJSON.decode_opt()]) :: Enumerable.t()
  def decode(enum, opts \\ []) do
    {parsed, max_depth} = prepare_opts!(opts)
    build_stream(enum, parsed, max_depth, false)
  end

  @doc """
  Returns a lazy stream yielding each decoded JSON value from `enum` of binary or iodata chunks.

  Raises `ExJSON.Decoder.UnexpectedTokenError`, `ExJSON.Decoder.UnexpectedEndOfBufferError`, or
  `ExJSON.Decoder.Error` on invalid or truncated JSON. Raises `ArgumentError` eagerly if `opts`
  are invalid.
  """
  @spec decode!(Enumerable.t(), [ExJSON.decode_opt()]) :: Enumerable.t()
  def decode!(enum, opts \\ []) do
    {parsed, max_depth} = prepare_opts!(opts)
    build_stream(enum, parsed, max_depth, true)
  end

  @doc """
  Decodes all whitespace-separated, newline-delimited (NDJSON), or concatenated JSON values in
  `input` into `{:ok, [values]}` or `{:error, reason}`.

  ## Examples

      iex> ExJSON.Stream.decode_many("{\\"a\\":1}\\n{\\"b\\":2}\\n")
      {:ok, [%{"a" => 1}, %{"b" => 2}]}

      iex> ExJSON.Stream.decode_many("   ")
      {:ok, []}

  """
  @spec decode_many(iodata(), [ExJSON.decode_opt()]) :: {:ok, [term()]} | {:error, term()}
  def decode_many(input, opts \\ []) do
    {parsed, max_depth} = prepare_opts!(opts)
    bin = to_bin(input)

    case drain_all(bin, 0, :idle, {parsed, max_depth, true}, []) do
      {:ok, rev_vals, <<>>, 0, :idle} -> {:ok, :lists.reverse(rev_vals)}
      {:error, _rev_vals, reason} -> {:error, reason}
    end
  end

  @doc """
  Decodes all whitespace-separated, newline-delimited (NDJSON), or concatenated JSON values in
  `input` into a list, raising on invalid or truncated JSON.
  """
  @spec decode_many!(iodata(), [ExJSON.decode_opt()]) :: [term()]
  def decode_many!(input, opts \\ []) do
    {parsed, max_depth} = prepare_opts!(opts)
    bin = to_bin(input)

    case drain_all(bin, 0, :idle, {parsed, max_depth, true}, []) do
      {:ok, rev_vals, <<>>, 0, :idle} -> :lists.reverse(rev_vals)
      {:error, _rev_vals, reason} -> raise_decode_error!(reason, bin)
    end
  end

  defp prepare_opts!([]), do: {:default, :infinity}

  defp prepare_opts!(opts) do
    case DecodeOptions.parse_opts!(opts) do
      :default -> {:default, :infinity}
      {_k, _c, _o, _f, {limit, limit}} = parsed -> {parsed, limit}
      parsed -> {parsed, :infinity}
    end
  end

  defp build_stream(enum, parsed, max_depth, bang?) do
    Stream.transform(
      enum,
      fn -> {:ok, <<>>, 0, :idle} end,
      fn chunk, state -> reduce_chunk(chunk, state, parsed, max_depth, bang?) end,
      fn state -> finish_stream(state, parsed, max_depth, bang?) end,
      fn _state -> :ok end
    )
  end

  defp reduce_chunk(_chunk, :halted, _parsed, _max_depth, _bang?), do: {:halt, :halted}

  defp reduce_chunk(_chunk, {:error, reason}, _parsed, _max_depth, false),
    do: {[{:error, reason}], :halted}

  defp reduce_chunk(_chunk, {:raise, reason, slice}, _parsed, _max_depth, true),
    do: raise_decode_error!(reason, slice)

  defp reduce_chunk(chunk, {:ok, buf, pos, mode}, parsed, max_depth, bang?) do
    chunk_bin = to_bin(chunk)

    if chunk_bin == <<>> do
      {[], {:ok, buf, pos, mode}}
    else
      next_buf = if buf == <<>>, do: chunk_bin, else: buf <> chunk_bin
      step_drain(next_buf, pos, mode, {parsed, max_depth, false}, bang?)
    end
  end

  defp step_drain(buf, pos, mode, ctx, bang?) do
    case drain_all(buf, pos, mode, ctx, []) do
      {:ok, rev_vals, rem_buf, rem_pos, rem_mode} ->
        {format_emitted(rev_vals, bang?), {:ok, rem_buf, rem_pos, rem_mode}}

      {:error, [], reason} ->
        handle_immediate_error(reason, buf, bang?)

      {:error, rev_vals, reason} ->
        next_state = if bang?, do: {:raise, reason, buf}, else: {:error, reason}
        {format_emitted(rev_vals, bang?), next_state}
    end
  end

  defp finish_stream(:halted, _parsed, _max_depth, _bang?), do: {[], :halted}

  defp finish_stream({:error, reason}, _parsed, _max_depth, false),
    do: {[{:error, reason}], :halted}

  defp finish_stream({:raise, reason, slice}, _parsed, _max_depth, true),
    do: raise_decode_error!(reason, slice)

  defp finish_stream({:ok, buf, pos, mode}, parsed, max_depth, bang?) do
    case drain_all(buf, pos, mode, {parsed, max_depth, true}, []) do
      {:ok, rev_vals, <<>>, 0, :idle} ->
        {format_emitted(rev_vals, bang?), :halted}

      {:error, [], reason} ->
        handle_immediate_error(reason, buf, bang?)

      {:error, rev_vals, reason} when not bang? ->
        {format_emitted(rev_vals, false) ++ [{:error, reason}], :halted}

      {:error, _rev_vals, reason} ->
        raise_decode_error!(reason, buf)
    end
  end

  defp handle_immediate_error(reason, _buf, false), do: {[{:error, reason}], :halted}
  defp handle_immediate_error(reason, buf, true), do: raise_decode_error!(reason, buf)

  defp format_emitted(rev_vals, true), do: :lists.reverse(rev_vals)
  defp format_emitted(rev_vals, false), do: rev_vals |> :lists.reverse() |> Enum.map(&{:ok, &1})

  # Incremental O(N) framing loop: resumes at byte `pos` with scanner state `mode`.
  defp drain_all(buf, 0, :idle, ctx, acc) do
    case skip_ws(buf) do
      <<>> -> {:ok, acc, <<>>, 0, :idle}
      trimmed -> start_value(trimmed, ctx, acc)
    end
  end

  defp drain_all(buf, pos, mode, ctx, acc) do
    scan_value(buf, pos, mode, ctx, acc)
  end

  defp start_value(<<c, _::binary>> = buf, {_parsed, max_depth, _eof?} = ctx, acc)
       when c in [?{, ?[] do
    if max_depth != :infinity and max_depth < 1 do
      {:error, acc, {:max_depth_exceeded, max_depth}}
    else
      scan_value(buf, 1, {:container, 1, :normal}, ctx, acc)
    end
  end

  defp start_value(<<?", _::binary>> = buf, ctx, acc) do
    scan_value(buf, 1, {:string, :in_str}, ctx, acc)
  end

  defp start_value(<<c, _::binary>> = buf, ctx, acc) when c in ?0..?9 or c == ?- do
    scan_value(buf, 1, :number, ctx, acc)
  end

  defp start_value(<<c, _::binary>> = buf, ctx, acc) when c in [?t, ?f, ?n] do
    scan_literal(buf, ctx, acc)
  end

  defp start_value(buf, _ctx, acc) do
    {:error, acc, {:unexpected_token, buf}}
  end

  defp scan_value(buf, pos, {:container, depth, sub}, ctx, acc) do
    scan_container(buf, pos, byte_size(buf), depth, sub, ctx, acc)
  end

  defp scan_value(buf, pos, {:string, sub}, ctx, acc) do
    scan_string(buf, pos, byte_size(buf), sub, ctx, acc)
  end

  defp scan_value(buf, pos, :number, ctx, acc) do
    scan_number(buf, pos, byte_size(buf), ctx, acc)
  end

  defp scan_value(buf, _pos, :literal, ctx, acc) do
    scan_literal(buf, ctx, acc)
  end

  defp scan_container(buf, pos, len, depth, sub, ctx, acc) when pos < len do
    byte = :binary.at(buf, pos)

    case sub do
      :normal ->
        step_container_normal(buf, pos, len, byte, depth, ctx, acc)

      :in_str ->
        next_sub =
          case byte do
            ?" -> :normal
            ?\\ -> :in_esc
            _ -> :in_str
          end

        scan_container(buf, pos + 1, len, depth, next_sub, ctx, acc)

      :in_esc ->
        scan_container(buf, pos + 1, len, depth, :in_str, ctx, acc)
    end
  end

  defp scan_container(buf, pos, _len, depth, sub, {parsed, _max_depth, eof?}, acc) do
    if eof? do
      fail_eof_slice(buf, parsed, acc)
    else
      {:ok, acc, buf, pos, {:container, depth, sub}}
    end
  end

  defp step_container_normal(buf, pos, len, byte, depth, {_parsed, max_depth, _eof?} = ctx, acc) do
    case byte do
      ?" ->
        scan_container(buf, pos + 1, len, depth, :in_str, ctx, acc)

      c when c in [?{, ?[] ->
        next_depth = depth + 1

        if max_depth != :infinity and next_depth > max_depth do
          {:error, acc, {:max_depth_exceeded, max_depth}}
        else
          scan_container(buf, pos + 1, len, next_depth, :normal, ctx, acc)
        end

      c when c in [?}, ?]] ->
        next_depth = depth - 1

        if next_depth == 0 do
          emit_slice(buf, pos + 1, ctx, acc)
        else
          scan_container(buf, pos + 1, len, next_depth, :normal, ctx, acc)
        end

      _ ->
        scan_container(buf, pos + 1, len, depth, :normal, ctx, acc)
    end
  end

  defp scan_string(buf, pos, len, sub, ctx, acc) when pos < len do
    byte = :binary.at(buf, pos)

    case sub do
      :in_str ->
        case byte do
          ?" -> emit_slice(buf, pos + 1, ctx, acc)
          ?\\ -> scan_string(buf, pos + 1, len, :in_esc, ctx, acc)
          _ -> scan_string(buf, pos + 1, len, :in_str, ctx, acc)
        end

      :in_esc ->
        scan_string(buf, pos + 1, len, :in_str, ctx, acc)
    end
  end

  defp scan_string(buf, pos, _len, sub, {parsed, _max_depth, eof?}, acc) do
    if eof? do
      fail_eof_slice(buf, parsed, acc)
    else
      {:ok, acc, buf, pos, {:string, sub}}
    end
  end

  defp scan_number(buf, pos, len, {parsed, _max_depth, _eof?} = ctx, acc) when pos < len do
    byte = :binary.at(buf, pos)

    cond do
      number_byte?(byte) -> scan_number(buf, pos + 1, len, ctx, acc)
      value_delimiter?(byte) -> emit_slice(buf, pos, ctx, acc)
      true -> fail_eof_slice(buf, parsed, acc)
    end
  end

  defp scan_number(buf, pos, _len, {_parsed, _max_depth, eof?} = ctx, acc) do
    if eof? do
      emit_slice(buf, pos, ctx, acc)
    else
      {:ok, acc, buf, pos, :number}
    end
  end

  defp scan_literal(buf, {parsed, _max_depth, eof?} = ctx, acc) do
    expected_len = if :binary.at(buf, 0) == ?f, do: 5, else: 4
    len = byte_size(buf)

    cond do
      len < expected_len ->
        if eof?, do: fail_eof_slice(buf, parsed, acc), else: check_literal_prefix(buf, acc)

      len == expected_len ->
        if eof?, do: emit_slice(buf, expected_len, ctx, acc), else: check_literal_prefix(buf, acc)

      true ->
        if value_delimiter?(:binary.at(buf, expected_len)) do
          emit_slice(buf, expected_len, ctx, acc)
        else
          fail_eof_slice(buf, parsed, acc)
        end
    end
  end

  defp check_literal_prefix(buf, acc) do
    expected =
      case :binary.at(buf, 0) do
        ?t -> "true"
        ?f -> "false"
        ?n -> "null"
      end

    if String.starts_with?(expected, buf) do
      {:ok, acc, buf, byte_size(buf), :literal}
    else
      {:error, acc, {:unexpected_token, buf}}
    end
  end

  defp emit_slice(buf, end_pos, {parsed, _max_depth, _eof?} = ctx, acc) do
    slice = binary_part(buf, 0, end_pos)

    case decode_slice(slice, parsed) do
      {:ok, val} ->
        rem_len = byte_size(buf) - end_pos
        rest = if rem_len == 0, do: <<>>, else: binary_part(buf, end_pos, rem_len)
        drain_all(rest, 0, :idle, ctx, [val | acc])

      {:error, reason} ->
        {:error, acc, reason}
    end
  end

  defp fail_eof_slice(buf, parsed, acc) do
    case decode_slice(buf, parsed) do
      {:error, reason} -> {:error, acc, reason}
      {:ok, _val} -> {:error, acc, :unexpected_end_of_buffer}
    end
  end

  defp decode_slice(slice, :default), do: Parser.decode(slice)
  defp decode_slice(slice, parsed), do: DecodeOptions.decode(slice, parsed)

  defp raise_decode_error!(:unexpected_end_of_buffer, bin) do
    raise UnexpectedEndOfBufferError, position: byte_size(bin)
  end

  defp raise_decode_error!({:unexpected_token, token}, bin) do
    raise UnexpectedTokenError,
      token: token,
      position: UnexpectedTokenError.token_position(bin, token)
  end

  defp raise_decode_error!({:duplicate_key, key}, _bin) do
    raise DecoderError,
      reason: {:duplicate_key, key},
      message: "Invalid JSON - duplicate key #{inspect(key)}"
  end

  defp raise_decode_error!({:max_depth_exceeded, limit}, _bin) do
    raise DecoderError,
      reason: {:max_depth_exceeded, limit},
      message: "Invalid JSON - maximum nesting depth #{limit} exceeded"
  end

  defp raise_decode_error!(other, _bin) do
    raise DecoderError,
      reason: other,
      message: "Invalid JSON - #{inspect(other)}"
  end

  defp skip_ws(<<ws, rest::binary>>) when ws in [?\s, ?\n, ?\r, ?\t], do: skip_ws(rest)
  defp skip_ws(rest), do: rest

  defp number_byte?(c)
       when c in ?0..?9 or c in [?., ?e, ?E, ?+, ?-],
       do: true

  defp number_byte?(_), do: false

  defp value_delimiter?(c) when c in [?\s, ?\n, ?\r, ?\t, ?{, ?[, ?"], do: true
  defp value_delimiter?(_), do: false

  defp to_bin(input) when is_binary(input), do: input
  defp to_bin(input), do: :erlang.iolist_to_binary(input)
end
