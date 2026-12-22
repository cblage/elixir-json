defmodule ExJSON.Stream do
  @moduledoc """
  Lazy streaming and NDJSON (JSON Lines) encoder and decoder over arbitrary binary or iodata
  chunks.

  `decode/2`, `decode!/2`, `decode_many/2`, and `decode_many!/2` frame values incrementally using
  7-byte SWAR scanning across arbitrary chunk boundaries (including mid-UTF-8 sequences,
  mid-escapes, mid-numbers, and nested containers), concatenated JSON values (`{"a":1}{"b":2}`),
  and newline-delimited JSON (`File.stream!(path, :line)` or `File.stream!(path, 64_000)`).

  Decoding accepts all `ExJSON.decode/2` options (`:keys`, `:strings`, `:objects`, `:floats`,
  `:duplicate_keys`, and `:max_depth`) plus `:max_buffer_size` (`:infinity` or a positive integer
  capping the byte size of any single JSON value in the stream). Both `:max_depth` and
  `:max_buffer_size` are enforced incrementally during framing so adversarial streams fail
  immediately without buffering unbounded memory.

  `encode/2`, `encode!/2`, `encode_to_iodata/2`, and `encode_to_iodata!/2` lazily encode any
  `Enumerable` of Elixir terms into newline-delimited JSON (configurable via `:record_separator`),
  accepting all `ExJSON.encode/2` options (`:escape`, `:maps`, `:pretty`, and `:sort_keys`).

  ## Examples

      iex> ["{\\"a\\":", "1}\\n{\\"b\\":2}\\n"] |> ExJSON.Stream.decode!() |> Enum.to_list()
      [%{"a" => 1}, %{"b" => 2}]

      iex> ExJSON.Stream.decode_many!(~S({"a":1}{"b":2}[3]))
      [%{"a" => 1}, %{"b" => 2}, [3]]

      iex> [%{a: 1}, %{b: 2}] |> ExJSON.Stream.encode!() |> Enum.join()
      "{\\"a\\":1}\\n{\\"b\\":2}\\n"

  """

  import Bitwise

  alias ExJSON.Decoder.Error, as: DecoderError
  alias ExJSON.Decoder.UnexpectedEndOfBufferError
  alias ExJSON.Decoder.UnexpectedTokenError
  alias ExJSON.Encoder.Helpers, as: EncoderHelpers
  alias ExJSON.Encoder.Options, as: EncodeOptions
  alias ExJSON.Parser
  alias ExJSON.Parser.Options, as: DecodeOptions

  @ones7 0x01010101010101
  @high7 0x80808080808080
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C
  @brack_mask7 0xD9D9D9D9D9D9D9
  @brack_val7 0x59595959595959

  @type decode_opt ::
          ExJSON.decode_opt()
          | {:max_buffer_size, :infinity | pos_integer()}

  @type encode_opt ::
          ExJSON.encode_opt()
          | {:record_separator, iodata()}

  @doc """
  Returns a lazy stream yielding `{:ok, value}` for each complete JSON value decoded from
  `enum` of binary or iodata chunks.

  On invalid, truncated, or oversized JSON, yields `{:error, reason}` once and halts the stream.
  Raises `ArgumentError` eagerly if `opts` are invalid.

  ## Options

  Accepts all `ExJSON.decode/2` options plus:

    * `:max_buffer_size` - `:infinity` (default) or a positive integer capping the byte size of
      any single JSON value in the stream; larger values fail immediately with
      `{:error, {:max_buffer_size_exceeded, limit}}`.

  ## Examples

      iex> ["1\\n2\\n"] |> ExJSON.Stream.decode() |> Enum.to_list()
      [{:ok, 1}, {:ok, 2}]

  """
  @spec decode(Enumerable.t(), [decode_opt()]) :: Enumerable.t()
  def decode(enum, opts \\ []) do
    {parsed, max_depth, max_buf} = prepare_decode_opts!(opts)
    build_decode_stream(enum, parsed, max_depth, max_buf, false)
  end

  @doc """
  Returns a lazy stream yielding each decoded JSON value from `enum` of binary or iodata chunks.

  Raises `ExJSON.Decoder.UnexpectedTokenError`, `ExJSON.Decoder.UnexpectedEndOfBufferError`, or
  `ExJSON.Decoder.Error` on invalid, truncated, or oversized JSON. Raises `ArgumentError` eagerly
  if `opts` are invalid.
  """
  @spec decode!(Enumerable.t(), [decode_opt()]) :: Enumerable.t()
  def decode!(enum, opts \\ []) do
    {parsed, max_depth, max_buf} = prepare_decode_opts!(opts)
    build_decode_stream(enum, parsed, max_depth, max_buf, true)
  end

  @doc """
  Decodes all whitespace-separated, newline-delimited (NDJSON), or concatenated JSON values in
  `input` into `{:ok, [values]}` or `{:error, reason}`.

  Accepts the same options as `decode/2`.

  ## Examples

      iex> ExJSON.Stream.decode_many("{\\"a\\":1}\\n{\\"b\\":2}\\n")
      {:ok, [%{"a" => 1}, %{"b" => 2}]}

      iex> ExJSON.Stream.decode_many("   ")
      {:ok, []}

  """
  @spec decode_many(iodata(), [decode_opt()]) :: {:ok, [term()]} | {:error, term()}
  def decode_many(input, opts \\ []) do
    {parsed, max_depth, max_buf} = prepare_decode_opts!(opts)
    bin = to_bin(input)
    ctx = {parsed, max_depth, max_buf, true}

    case drain_all(bin, 0, :idle, ctx, []) do
      {:ok, rev_vals, <<>>, 0, :idle} -> {:ok, :lists.reverse(rev_vals)}
      {:error, _rev_vals, reason} -> {:error, reason}
    end
  end

  @doc """
  Decodes all whitespace-separated, newline-delimited (NDJSON), or concatenated JSON values in
  `input` into a list, raising on invalid, truncated, or oversized JSON.
  """
  @spec decode_many!(iodata(), [decode_opt()]) :: [term()]
  def decode_many!(input, opts \\ []) do
    {parsed, max_depth, max_buf} = prepare_decode_opts!(opts)
    bin = to_bin(input)
    ctx = {parsed, max_depth, max_buf, true}

    case drain_all(bin, 0, :idle, ctx, []) do
      {:ok, rev_vals, <<>>, 0, :idle} -> :lists.reverse(rev_vals)
      {:error, _rev_vals, reason} -> raise_decode_error!(reason, bin)
    end
  end

  @doc """
  Returns a lazy stream encoding each term in `enum` into a JSON binary followed by
  `:record_separator` (default `"\\n"`), yielding `{:ok, binary}` per item.

  On an encoding error, yields `{:error, reason}` once and halts the stream. Raises
  `ArgumentError` eagerly if `opts` are invalid.

  ## Options

  Accepts all `ExJSON.encode/2` options (`:escape`, `:maps`, `:pretty`, `:sort_keys`) plus:

    * `:record_separator` - binary or iodata appended after each encoded record (default `"\\n"`).

  ## Examples

      iex> [1, 2] |> ExJSON.Stream.encode() |> Enum.to_list()
      [{:ok, "1\\n"}, {:ok, "2\\n"}]

  """
  @spec encode(Enumerable.t(), [encode_opt()]) :: Enumerable.t()
  def encode(enum, opts \\ []) do
    {parsed, sep} = prepare_encode_opts!(opts)
    build_encode_stream(enum, parsed, sep, false, false)
  end

  @doc """
  Returns a lazy stream encoding each term in `enum` into a JSON binary followed by
  `:record_separator` (default `"\\n"`), raising `ExJSON.Encoder.Error` or
  `Protocol.UndefinedError` on encoding failure.
  """
  @spec encode!(Enumerable.t(), [encode_opt()]) :: Enumerable.t()
  def encode!(enum, opts \\ []) do
    {parsed, sep} = prepare_encode_opts!(opts)
    build_encode_stream(enum, parsed, sep, false, true)
  end

  @doc """
  Returns a lazy stream encoding each term in `enum` into JSON iodata followed by
  `:record_separator` (default `"\\n"`), yielding `{:ok, iodata}` per item without intermediate
  binary flattening.

  On an encoding error, yields `{:error, reason}` once and halts the stream.
  """
  @spec encode_to_iodata(Enumerable.t(), [encode_opt()]) :: Enumerable.t()
  def encode_to_iodata(enum, opts \\ []) do
    {parsed, sep} = prepare_encode_opts!(opts)
    build_encode_stream(enum, parsed, sep, true, false)
  end

  @doc """
  Returns a lazy stream encoding each term in `enum` into JSON iodata followed by
  `:record_separator` (default `"\\n"`), raising on encoding failure.
  """
  @spec encode_to_iodata!(Enumerable.t(), [encode_opt()]) :: Enumerable.t()
  def encode_to_iodata!(enum, opts \\ []) do
    {parsed, sep} = prepare_encode_opts!(opts)
    build_encode_stream(enum, parsed, sep, true, true)
  end

  # Option preparation
  defp prepare_decode_opts!([]), do: {:default, :infinity, :infinity}

  defp prepare_decode_opts!(opts) when is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "expected keyword list of decode options, got: #{inspect(opts)}"
    end

    {max_buf, decode_opts} = extract_max_buffer_size!(opts, :infinity, [])

    case DecodeOptions.parse_opts!(decode_opts) do
      :default -> {:default, :infinity, max_buf}
      {_k, _c, _o, _f, {limit, limit}} = parsed -> {parsed, limit, max_buf}
      parsed -> {parsed, :infinity, max_buf}
    end
  end

  defp prepare_decode_opts!(opts) do
    raise ArgumentError, "expected keyword list of decode options, got: #{inspect(opts)}"
  end

  defp extract_max_buffer_size!([{:max_buffer_size, :infinity} | rest], _max_buf, acc),
    do: extract_max_buffer_size!(rest, :infinity, acc)

  defp extract_max_buffer_size!([{:max_buffer_size, limit} | rest], _max_buf, acc)
       when is_integer(limit) and limit >= 1,
       do: extract_max_buffer_size!(rest, limit, acc)

  defp extract_max_buffer_size!([{:max_buffer_size, other} | _], _max_buf, _acc) do
    raise ArgumentError,
          "invalid :max_buffer_size option: #{inspect(other)} " <>
            "(expected :infinity or a positive integer)"
  end

  defp extract_max_buffer_size!([opt | rest], max_buf, acc),
    do: extract_max_buffer_size!(rest, max_buf, [opt | acc])

  defp extract_max_buffer_size!([], max_buf, acc), do: {max_buf, :lists.reverse(acc)}

  defp prepare_encode_opts!([]), do: {:default, "\n"}

  defp prepare_encode_opts!(opts) when is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "expected keyword list of encode options, got: #{inspect(opts)}"
    end

    {sep, encode_opts} = extract_record_separator!(opts, "\n", [])
    {EncodeOptions.parse_opts!(encode_opts), sep}
  end

  defp prepare_encode_opts!(opts) do
    raise ArgumentError, "expected keyword list of encode options, got: #{inspect(opts)}"
  end

  defp extract_record_separator!([{:record_separator, sep} | rest], _sep, acc) do
    if valid_iodata?(sep) do
      extract_record_separator!(rest, sep, acc)
    else
      raise ArgumentError,
            "invalid :record_separator option: #{inspect(sep)} (expected iodata)"
    end
  end

  defp extract_record_separator!([opt | rest], sep, acc),
    do: extract_record_separator!(rest, sep, [opt | acc])

  defp extract_record_separator!([], sep, acc), do: {sep, :lists.reverse(acc)}

  # Streaming encoding
  defp build_encode_stream(enum, parsed, sep, iodata?, true) do
    cc = EncoderHelpers.check_pattern()

    Stream.map(enum, fn item ->
      io = [encode_item!(item, parsed, cc), sep]
      if iodata?, do: io, else: :erlang.iolist_to_binary(io)
    end)
  end

  defp build_encode_stream(enum, parsed, sep, iodata?, false) do
    enum
    |> Stream.transform(
      fn -> {:ok, EncoderHelpers.check_pattern()} end,
      fn
        _item, :halted ->
          {:halt, :halted}

        item, {:ok, cc} ->
          case encode_item(item, parsed, cc) do
            {:ok, encoded} ->
              io = [encoded, sep]
              out = if iodata?, do: io, else: :erlang.iolist_to_binary(io)
              {[{:ok, out}], {:ok, cc}}

            {:error, reason} ->
              {[{:error, reason}], :halted}
          end
      end,
      fn _state -> :ok end
    )
    |> halt_after_error()
  end

  defp encode_item(item, parsed, cc) do
    {:ok, EncodeOptions.encode_iodata_parsed(item, parsed, cc)}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
    :error, %Protocol.UndefinedError{protocol: ExJSON.Encoder} = e -> {:error, e}
  end

  defp encode_item!(item, parsed, cc) do
    EncodeOptions.encode_iodata_parsed(item, parsed, cc)
  catch
    :throw, {:ex_json_encode_error, reason} ->
      raise ExJSON.Encoder.Error, error_info: reason
  end

  # Streaming decoding
  defp build_decode_stream(enum, parsed, max_depth, max_buf, bang?) do
    chunk_ctx = {parsed, max_depth, max_buf, false}
    eof_ctx = {parsed, max_depth, max_buf, true}

    stream =
      Stream.transform(
        enum,
        fn -> {:ok, <<>>, 0, :idle} end,
        fn chunk, state -> reduce_chunk(chunk, state, chunk_ctx, bang?) end,
        fn state -> finish_stream(state, eof_ctx, bang?) end,
        fn _state -> :ok end
      )

    if bang?, do: stream, else: halt_after_error(stream)
  end

  defp reduce_chunk(_chunk, :halted, _ctx, _bang?), do: {:halt, :halted}

  defp reduce_chunk(chunk, {:ok, buf, pos, mode}, ctx, bang?) do
    chunk_bin = to_bin(chunk)

    if chunk_bin == <<>> do
      {[], {:ok, buf, pos, mode}}
    else
      next_buf = if buf == <<>>, do: chunk_bin, else: buf <> chunk_bin
      step_drain(next_buf, pos, mode, ctx, bang?)
    end
  end

  defp step_drain(buf, pos, mode, ctx, bang?) do
    case drain_all(buf, pos, mode, ctx, []) do
      {:ok, rev_vals, rem_buf, rem_pos, rem_mode} ->
        {format_emitted(rev_vals, bang?), {:ok, rem_buf, rem_pos, rem_mode}}

      {:error, [], reason} ->
        handle_immediate_error(reason, buf, bang?)

      {:error, rev_vals, reason} when bang? ->
        {Stream.concat(format_emitted(rev_vals, true), raise_stream(reason, buf)), :halted}

      {:error, rev_vals, reason} ->
        {format_emitted(rev_vals, false) ++ [{:error, reason}], :halted}
    end
  end

  defp finish_stream(:halted, _ctx, _bang?), do: {[], :halted}

  defp finish_stream({:ok, buf, pos, mode}, ctx, bang?) do
    case drain_all(buf, pos, mode, ctx, []) do
      {:ok, rev_vals, <<>>, 0, :idle} ->
        {format_emitted(rev_vals, bang?), :halted}

      {:error, [], reason} ->
        handle_immediate_error(reason, buf, bang?)

      {:error, rev_vals, reason} when not bang? ->
        {format_emitted(rev_vals, false) ++ [{:error, reason}], :halted}

      {:error, rev_vals, reason} ->
        {Stream.concat(format_emitted(rev_vals, true), raise_stream(reason, buf)), :halted}
    end
  end

  defp handle_immediate_error(reason, _buf, false), do: {[{:error, reason}], :halted}
  defp handle_immediate_error(reason, buf, true), do: raise_decode_error!(reason, buf)

  # Halts upstream immediately after yielding {:error, _} without pulling another chunk.
  defp halt_after_error(stream) do
    fn acc, fun ->
      stream
      |> Enumerable.reduce(acc, &halt_after_error_step(&1, &2, fun))
      |> wrap_halt_result()
    end
  end

  defp halt_after_error_step({:error, _} = err, inner_acc, fun) do
    case fun.(err, inner_acc) do
      {:cont, next_acc} -> {:halt, next_acc}
      {:halt, next_acc} -> {:halt, next_acc}
      {:suspend, next_acc} -> {:halt, {:__ex_json_suspended__, next_acc}}
    end
  end

  defp halt_after_error_step(item, inner_acc, fun), do: fun.(item, inner_acc)

  defp wrap_halt_result({:halted, {:__ex_json_suspended__, next_acc}}) do
    {:suspended, next_acc, &halted_continuation/1}
  end

  defp wrap_halt_result({:suspended, acc, cont}) do
    {:suspended, acc, fn cmd -> cmd |> cont.() |> wrap_halt_result() end}
  end

  defp wrap_halt_result(other), do: other

  defp halted_continuation({:cont, acc}), do: {:halted, acc}
  defp halted_continuation({:halt, acc}), do: {:halted, acc}
  defp halted_continuation({:suspend, acc}), do: {:suspended, acc, &halted_continuation/1}

  defp raise_stream(reason, slice) do
    fn
      {:halt, acc}, _fun -> {:halted, acc}
      {:suspend, acc}, fun -> {:suspended, acc, &raise_stream(reason, slice).(&1, fun)}
      {:cont, _acc}, _fun -> raise_decode_error!(reason, slice)
    end
  end

  defp format_emitted(rev_vals, true), do: :lists.reverse(rev_vals)
  defp format_emitted(rev_vals, false), do: rev_vals |> :lists.reverse() |> Enum.map(&{:ok, &1})

  # Incremental O(N) 7-byte SWAR framing loop: resumes at byte `pos` with scanner state `mode`.
  defp drain_all(buf, 0, :idle, ctx, acc) do
    case skip_ws(buf) do
      <<>> -> {:ok, acc, <<>>, 0, :idle}
      trimmed -> start_value(trimmed, ctx, acc)
    end
  end

  defp drain_all(buf, pos, mode, ctx, acc) do
    rem = binary_part(buf, pos, byte_size(buf) - pos)
    scan_value(rem, buf, pos, mode, ctx, acc)
  end

  defp start_value(<<c, rest::binary>> = buf, {_p, max_depth, max_buf, _e} = ctx, acc)
       when c in [?{, ?[] do
    cond do
      max_depth != :infinity and max_depth < 1 ->
        {:error, acc, {:max_depth_exceeded, max_depth}}

      max_buf != :infinity and max_buf < 2 ->
        {:error, acc, {:max_buffer_size_exceeded, max_buf}}

      true ->
        scan_container(rest, buf, 1, 1, ctx, acc)
    end
  end

  defp start_value(<<?", rest::binary>> = buf, {_p, _md, max_buf, _e} = ctx, acc) do
    if max_buf != :infinity and max_buf < 2 do
      {:error, acc, {:max_buffer_size_exceeded, max_buf}}
    else
      scan_string(rest, buf, 1, ctx, acc)
    end
  end

  defp start_value(<<c, rest::binary>> = buf, ctx, acc) when c in ?0..?9 or c == ?- do
    scan_number(rest, buf, 1, ctx, acc)
  end

  defp start_value(<<c, _::binary>> = buf, ctx, acc) when c in [?t, ?f, ?n] do
    scan_literal(buf, ctx, acc)
  end

  defp start_value(buf, _ctx, acc), do: {:error, acc, {:unexpected_token, buf}}

  defp scan_value(rem, buf, pos, {:container, depth, :normal}, ctx, acc),
    do: scan_container(rem, buf, pos, depth, ctx, acc)

  defp scan_value(rem, buf, pos, {:container, depth, :in_str}, ctx, acc),
    do: scan_container_str(rem, buf, pos, depth, ctx, acc)

  defp scan_value(<<_, rest::binary>>, buf, pos, {:container, depth, :in_esc}, ctx, acc),
    do: scan_container_str(rest, buf, pos + 1, depth, ctx, acc)

  defp scan_value(<<>>, buf, pos, {:container, depth, :in_esc}, ctx, acc),
    do: incomplete_bounded(buf, pos, {:container, depth, :in_esc}, ctx, acc)

  defp scan_value(rem, buf, pos, {:string, :in_str}, ctx, acc),
    do: scan_string(rem, buf, pos, ctx, acc)

  defp scan_value(<<_, rest::binary>>, buf, pos, {:string, :in_esc}, ctx, acc),
    do: scan_string(rest, buf, pos + 1, ctx, acc)

  defp scan_value(<<>>, buf, pos, {:string, :in_esc}, ctx, acc),
    do: incomplete_bounded(buf, pos, {:string, :in_esc}, ctx, acc)

  defp scan_value(rem, buf, pos, :number, ctx, acc),
    do: scan_number(rem, buf, pos, ctx, acc)

  defp scan_value(_rem, buf, _pos, :literal, ctx, acc),
    do: scan_literal(buf, ctx, acc)

  defp scan_container(
         <<w::56, next::binary>>,
         buf,
         pos,
         depth,
         {_p, max_depth, max_buf, _e} = ctx,
         acc
       )
       when max_buf == :infinity or pos + 7 <= max_buf do
    z1 = bxor(w, @quot7)
    z2 = bxor(w &&& @brack_mask7, @brack_val7)

    if (((z1 - @ones7 &&& bnot(z1)) ||| (z2 - @ones7 &&& bnot(z2))) &&& @high7) == 0 do
      scan_container(next, buf, pos + 7, depth, ctx, acc)
    else
      case step_container_word(w, 48, pos, depth, max_depth) do
        {:c, next_pos, next_depth} ->
          scan_container(next, buf, next_pos, next_depth, ctx, acc)

        {:s, next_pos, next_depth} ->
          scan_container_str(next, buf, next_pos, next_depth, ctx, acc)

        {:esc, next_pos, next_depth} ->
          scan_container_str_esc(next, buf, next_pos, next_depth, ctx, acc)

        {:emit, end_pos} ->
          emit_slice(buf, end_pos, ctx, acc)

        {:err, reason} ->
          {:error, acc, reason}
      end
    end
  end

  defp scan_container(rem, buf, pos, depth, ctx, acc) do
    scan_container_byte(rem, buf, pos, depth, ctx, acc)
  end

  defp step_container_word(_w, shift, pos, depth, _max_depth) when shift < 0 do
    {:c, pos, depth}
  end

  defp step_container_word(w, shift, pos, depth, max_depth) do
    case w >>> shift &&& 0xFF do
      ?" ->
        step_container_str_word(w, shift - 8, pos + 1, depth, max_depth)

      c when c in [?{, ?[] ->
        next_depth = depth + 1

        if max_depth != :infinity and next_depth > max_depth do
          {:err, {:max_depth_exceeded, max_depth}}
        else
          step_container_word(w, shift - 8, pos + 1, next_depth, max_depth)
        end

      c when c in [?}, ?]] ->
        if depth == 1 do
          {:emit, pos + 1}
        else
          step_container_word(w, shift - 8, pos + 1, depth - 1, max_depth)
        end

      _ ->
        step_container_word(w, shift - 8, pos + 1, depth, max_depth)
    end
  end

  defp scan_container_byte(<<_, _::binary>>, _buf, pos, _depth, {_p, _md, max_buf, _e}, acc)
       when max_buf != :infinity and pos >= max_buf do
    {:error, acc, {:max_buffer_size_exceeded, max_buf}}
  end

  defp scan_container_byte(<<?", rest::binary>>, buf, pos, depth, ctx, acc) do
    scan_container_str_byte(rest, buf, pos + 1, depth, ctx, acc)
  end

  defp scan_container_byte(
         <<c, rest::binary>>,
         buf,
         pos,
         depth,
         {_p, max_depth, _mb, _e} = ctx,
         acc
       )
       when c in [?{, ?[] do
    next_depth = depth + 1

    if max_depth != :infinity and next_depth > max_depth do
      {:error, acc, {:max_depth_exceeded, max_depth}}
    else
      scan_container_byte(rest, buf, pos + 1, next_depth, ctx, acc)
    end
  end

  defp scan_container_byte(<<c, _::binary>>, buf, pos, 1, ctx, acc) when c in [?}, ?]] do
    emit_slice(buf, pos + 1, ctx, acc)
  end

  defp scan_container_byte(<<c, rest::binary>>, buf, pos, depth, ctx, acc) when c in [?}, ?]] do
    scan_container_byte(rest, buf, pos + 1, depth - 1, ctx, acc)
  end

  defp scan_container_byte(<<_, rest::binary>>, buf, pos, depth, ctx, acc) do
    scan_container_byte(rest, buf, pos + 1, depth, ctx, acc)
  end

  defp scan_container_byte(<<>>, buf, pos, depth, ctx, acc) do
    incomplete_bounded(buf, pos, {:container, depth, :normal}, ctx, acc)
  end

  defp scan_container_str(
         <<w::56, next::binary>>,
         buf,
         pos,
         depth,
         {_p, max_depth, max_buf, _e} = ctx,
         acc
       )
       when max_buf == :infinity or pos + 7 <= max_buf do
    z1 = bxor(w, @quot7)
    z2 = bxor(w, @bslh7)

    if (((z1 - @ones7 &&& bnot(z1)) ||| (z2 - @ones7 &&& bnot(z2))) &&& @high7) == 0 do
      scan_container_str(next, buf, pos + 7, depth, ctx, acc)
    else
      case step_container_str_word(w, 48, pos, depth, max_depth) do
        {:s, next_pos, next_depth} ->
          scan_container_str(next, buf, next_pos, next_depth, ctx, acc)

        {:c, next_pos, next_depth} ->
          scan_container(next, buf, next_pos, next_depth, ctx, acc)

        {:esc, next_pos, next_depth} ->
          scan_container_str_esc(next, buf, next_pos, next_depth, ctx, acc)

        {:emit, end_pos} ->
          emit_slice(buf, end_pos, ctx, acc)

        {:err, reason} ->
          {:error, acc, reason}
      end
    end
  end

  defp scan_container_str(rem, buf, pos, depth, ctx, acc) do
    scan_container_str_byte(rem, buf, pos, depth, ctx, acc)
  end

  defp step_container_str_word(_w, shift, pos, depth, _max_depth) when shift < 0 do
    {:s, pos, depth}
  end

  defp step_container_str_word(w, shift, pos, depth, max_depth) do
    case w >>> shift &&& 0xFF do
      ?" ->
        step_container_word(w, shift - 8, pos + 1, depth, max_depth)

      ?\\ ->
        if shift >= 8 do
          step_container_str_word(w, shift - 16, pos + 2, depth, max_depth)
        else
          {:esc, pos + 1, depth}
        end

      _ ->
        step_container_str_word(w, shift - 8, pos + 1, depth, max_depth)
    end
  end

  defp scan_container_str_esc(<<_, _::binary>>, _buf, pos, _depth, {_p, _md, max_buf, _e}, acc)
       when max_buf != :infinity and pos >= max_buf do
    {:error, acc, {:max_buffer_size_exceeded, max_buf}}
  end

  defp scan_container_str_esc(<<_, rest::binary>>, buf, pos, depth, ctx, acc) do
    scan_container_str(rest, buf, pos + 1, depth, ctx, acc)
  end

  defp scan_container_str_esc(<<>>, buf, pos, depth, ctx, acc) do
    incomplete_bounded(buf, pos, {:container, depth, :in_esc}, ctx, acc)
  end

  defp scan_container_str_byte(<<_, _::binary>>, _buf, pos, _depth, {_p, _md, max_buf, _e}, acc)
       when max_buf != :infinity and pos >= max_buf do
    {:error, acc, {:max_buffer_size_exceeded, max_buf}}
  end

  defp scan_container_str_byte(<<?", rest::binary>>, buf, pos, depth, ctx, acc) do
    scan_container_byte(rest, buf, pos + 1, depth, ctx, acc)
  end

  defp scan_container_str_byte(<<?\\, _, rest::binary>>, buf, pos, depth, ctx, acc) do
    scan_container_str_byte(rest, buf, pos + 2, depth, ctx, acc)
  end

  defp scan_container_str_byte(<<?\\>>, buf, pos, depth, ctx, acc) do
    incomplete_bounded(buf, pos + 1, {:container, depth, :in_esc}, ctx, acc)
  end

  defp scan_container_str_byte(<<_, rest::binary>>, buf, pos, depth, ctx, acc) do
    scan_container_str_byte(rest, buf, pos + 1, depth, ctx, acc)
  end

  defp scan_container_str_byte(<<>>, buf, pos, depth, ctx, acc) do
    incomplete_bounded(buf, pos, {:container, depth, :in_str}, ctx, acc)
  end

  defp scan_string(
         <<w::56, next::binary>>,
         buf,
         pos,
         {_p, _md, max_buf, _e} = ctx,
         acc
       )
       when max_buf == :infinity or pos + 7 <= max_buf do
    z1 = bxor(w, @quot7)
    z2 = bxor(w, @bslh7)

    if (((z1 - @ones7 &&& bnot(z1)) ||| (z2 - @ones7 &&& bnot(z2))) &&& @high7) == 0 do
      scan_string(next, buf, pos + 7, ctx, acc)
    else
      case step_string_word(w, 48, pos) do
        {:s, next_pos} -> scan_string(next, buf, next_pos, ctx, acc)
        {:esc, next_pos} -> scan_string_esc(next, buf, next_pos, ctx, acc)
        {:emit, end_pos} -> emit_slice(buf, end_pos, ctx, acc)
      end
    end
  end

  defp scan_string(rem, buf, pos, ctx, acc) do
    scan_string_byte(rem, buf, pos, ctx, acc)
  end

  defp step_string_word(_w, shift, pos) when shift < 0, do: {:s, pos}

  defp step_string_word(w, shift, pos) do
    case w >>> shift &&& 0xFF do
      ?" ->
        {:emit, pos + 1}

      ?\\ ->
        if shift >= 8 do
          step_string_word(w, shift - 16, pos + 2)
        else
          {:esc, pos + 1}
        end

      _ ->
        step_string_word(w, shift - 8, pos + 1)
    end
  end

  defp scan_string_esc(<<_, _::binary>>, _buf, pos, {_p, _md, max_buf, _e}, acc)
       when max_buf != :infinity and pos >= max_buf do
    {:error, acc, {:max_buffer_size_exceeded, max_buf}}
  end

  defp scan_string_esc(<<_, rest::binary>>, buf, pos, ctx, acc) do
    scan_string(rest, buf, pos + 1, ctx, acc)
  end

  defp scan_string_esc(<<>>, buf, pos, ctx, acc) do
    incomplete_bounded(buf, pos, {:string, :in_esc}, ctx, acc)
  end

  defp scan_string_byte(<<_, _::binary>>, _buf, pos, {_p, _md, max_buf, _e}, acc)
       when max_buf != :infinity and pos >= max_buf do
    {:error, acc, {:max_buffer_size_exceeded, max_buf}}
  end

  defp scan_string_byte(<<?", _::binary>>, buf, pos, ctx, acc) do
    emit_slice(buf, pos + 1, ctx, acc)
  end

  defp scan_string_byte(<<?\\, _, rest::binary>>, buf, pos, ctx, acc) do
    scan_string_byte(rest, buf, pos + 2, ctx, acc)
  end

  defp scan_string_byte(<<?\\>>, buf, pos, ctx, acc) do
    incomplete_bounded(buf, pos + 1, {:string, :in_esc}, ctx, acc)
  end

  defp scan_string_byte(<<_, rest::binary>>, buf, pos, ctx, acc) do
    scan_string_byte(rest, buf, pos + 1, ctx, acc)
  end

  defp scan_string_byte(<<>>, buf, pos, ctx, acc) do
    incomplete_bounded(buf, pos, {:string, :in_str}, ctx, acc)
  end

  defp incomplete_bounded(buf, pos, mode, {parsed, _md, max_buf, eof?}, acc) do
    cond do
      max_buf != :infinity and pos >= max_buf ->
        {:error, acc, {:max_buffer_size_exceeded, max_buf}}

      eof? ->
        fail_eof_slice(buf, parsed, acc)

      true ->
        {:ok, acc, buf, pos, mode}
    end
  end

  defp scan_number(<<byte, rest::binary>>, buf, pos, {parsed, _md, max_buf, _e} = ctx, acc) do
    cond do
      number_byte?(byte) ->
        if max_buf != :infinity and pos >= max_buf do
          {:error, acc, {:max_buffer_size_exceeded, max_buf}}
        else
          scan_number(rest, buf, pos + 1, ctx, acc)
        end

      value_delimiter?(byte) ->
        if max_buf != :infinity and pos > max_buf do
          {:error, acc, {:max_buffer_size_exceeded, max_buf}}
        else
          emit_slice(buf, pos, ctx, acc)
        end

      true ->
        fail_eof_slice(buf, parsed, acc)
    end
  end

  defp scan_number(<<>>, buf, pos, {_p, _md, max_buf, eof?} = ctx, acc) do
    cond do
      max_buf != :infinity and pos > max_buf ->
        {:error, acc, {:max_buffer_size_exceeded, max_buf}}

      eof? ->
        emit_slice(buf, pos, ctx, acc)

      true ->
        {:ok, acc, buf, pos, :number}
    end
  end

  defp scan_literal(buf, {_p, _md, max_buf, _e} = ctx, acc) do
    expected_len = if :binary.at(buf, 0) == ?f, do: 5, else: 4

    if max_buf != :infinity and expected_len > max_buf do
      {:error, acc, {:max_buffer_size_exceeded, max_buf}}
    else
      scan_literal_len(buf, byte_size(buf), expected_len, ctx, acc)
    end
  end

  defp scan_literal_len(buf, len, expected_len, {parsed, _md, _mb, true}, acc)
       when len < expected_len do
    fail_eof_slice(buf, parsed, acc)
  end

  defp scan_literal_len(buf, len, expected_len, _ctx, acc) when len < expected_len do
    check_literal_prefix(buf, acc)
  end

  defp scan_literal_len(buf, expected_len, expected_len, {_p, _md, _mb, true} = ctx, acc) do
    emit_slice(buf, expected_len, ctx, acc)
  end

  defp scan_literal_len(buf, expected_len, expected_len, _ctx, acc) do
    check_literal_prefix(buf, acc)
  end

  defp scan_literal_len(buf, _len, expected_len, {parsed, _md, _mb, _e} = ctx, acc) do
    if value_delimiter?(:binary.at(buf, expected_len)) do
      emit_slice(buf, expected_len, ctx, acc)
    else
      fail_eof_slice(buf, parsed, acc)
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

  defp emit_slice(buf, end_pos, {parsed, _md, _mb, _e} = ctx, acc) do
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

  defp raise_decode_error!({:max_buffer_size_exceeded, limit}, _bin) do
    raise DecoderError,
      reason: {:max_buffer_size_exceeded, limit},
      message: "Invalid JSON - maximum buffer size #{limit} exceeded"
  end

  defp raise_decode_error!(other, _bin) do
    raise DecoderError,
      reason: other,
      message: "Invalid JSON - #{inspect(other)}"
  end

  defp skip_ws(<<ws, rest::binary>>) when ws in [?\s, ?\n, ?\r, ?\t], do: skip_ws(rest)
  defp skip_ws(rest), do: rest

  defp number_byte?(c) when c in ?0..?9 or c in [?., ?e, ?E, ?+, ?-], do: true
  defp number_byte?(_), do: false

  defp value_delimiter?(c) when c in [?\s, ?\n, ?\r, ?\t, ?{, ?[, ?"], do: true
  defp value_delimiter?(_), do: false

  defp valid_iodata?(sep) when is_binary(sep), do: true

  defp valid_iodata?(sep) when is_list(sep) do
    _ = :erlang.iolist_size(sep)
    true
  rescue
    ArgumentError -> false
  end

  defp valid_iodata?(_), do: false

  defp to_bin(input) when is_binary(input), do: input
  defp to_bin(input), do: :erlang.iolist_to_binary(input)
end
