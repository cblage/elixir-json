defprotocol ExJSON.Encoder.Iodata do
  @moduledoc false
  @fallback_to_any true

  @spec encode_iodata(term(), term()) :: iodata()
  def encode_iodata(value, opts)
end

defimpl ExJSON.Encoder.Iodata, for: [Date, Time, NaiveDateTime, DateTime] do
  def encode_iodata(value, _opts) do
    [?", @for.to_iso8601(value), ?"]
  end
end

if Code.ensure_loaded?(Duration) do
  defimpl ExJSON.Encoder.Iodata, for: Duration do
    def encode_iodata(value, _opts) do
      [?", Duration.to_iso8601(value), ?"]
    end
  end
end

if Code.ensure_loaded?(Decimal) do
  defimpl ExJSON.Encoder.Iodata, for: Decimal do
    def encode_iodata(value, _opts) do
      [?", Decimal.to_string(value, :normal), ?"]
    end
  end
end

defmodule ExJSON.Encoder.JsonEscape do
  @moduledoc false

  import Bitwise

  alias ExJSON.Encoder.Helpers

  @hex_digits {?0, ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?A, ?B, ?C, ?D, ?E, ?F}
  @html_escape_chars ["/", "<", <<0xE2, 0x80, 0xA8>>, <<0xE2, 0x80, 0xA9>>]
  @js_escape_chars [<<0xE2, 0x80, 0xA8>>, <<0xE2, 0x80, 0xA9>>]

  @spec apply_iodata(iodata(), term()) :: iodata()
  def apply_iodata(iodata, {mode, _maps, _cc} = opts)
      when mode in [:html_safe, :javascript_safe, :unicode_safe] do
    iodata
    |> Helpers.validate_custom_utf8_iodata!()
    |> apply_binary(opts)
  end

  def apply_iodata(iodata, _opts), do: iodata

  @spec apply_binary(binary(), term()) :: iodata()
  def apply_binary(bin, {:html_safe, _maps, _cc}) do
    if :binary.match(bin, @html_escape_chars) == :nomatch do
      bin
    else
      rewrite_json(bin, :html_safe)
    end
  end

  def apply_binary(bin, {:javascript_safe, _maps, _cc}) do
    if :binary.match(bin, @js_escape_chars) == :nomatch do
      bin
    else
      rewrite_json(bin, :javascript_safe)
    end
  end

  def apply_binary(bin, {:unicode_safe, _maps, _cc}) do
    rewrite_json(bin, :unicode_safe)
  end

  def apply_binary(bin, _opts), do: bin

  defp rewrite_json(bin, mode), do: rewrite_outer(bin, mode, [])

  defp rewrite_outer(<<>>, _mode, acc), do: :lists.reverse(acc)
  defp rewrite_outer(<<?", rest::binary>>, mode, acc), do: rewrite_str(rest, mode, [?" | acc])
  defp rewrite_outer(<<c, rest::binary>>, mode, acc), do: rewrite_outer(rest, mode, [c | acc])

  defp rewrite_str(<<>>, _mode, acc), do: :lists.reverse(acc)
  defp rewrite_str(<<?", rest::binary>>, mode, acc), do: rewrite_outer(rest, mode, [?" | acc])

  defp rewrite_str(<<?\\, next, rest::binary>>, mode, acc),
    do: rewrite_str(rest, mode, [<<?\\, next>> | acc])

  defp rewrite_str(<<?\\>>, _mode, acc), do: :lists.reverse([?\\ | acc])

  defp rewrite_str(<<?/, rest::binary>>, :html_safe, acc),
    do: rewrite_str(rest, :html_safe, ["\\/" | acc])

  defp rewrite_str(<<?<, rest::binary>>, :html_safe, acc),
    do: rewrite_str(rest, :html_safe, ["\\u003C" | acc])

  defp rewrite_str(<<0xE2, 0x80, 0xA8, rest::binary>>, mode, acc)
       when mode in [:html_safe, :javascript_safe],
       do: rewrite_str(rest, mode, ["\\u2028" | acc])

  defp rewrite_str(<<0xE2, 0x80, 0xA9, rest::binary>>, mode, acc)
       when mode in [:html_safe, :javascript_safe],
       do: rewrite_str(rest, mode, ["\\u2029" | acc])

  defp rewrite_str(<<cp::utf8, rest::binary>>, :unicode_safe, acc) when cp >= 0x80,
    do: rewrite_str(rest, :unicode_safe, [encode_unicode_cp(cp) | acc])

  defp rewrite_str(<<c, rest::binary>>, mode, acc), do: rewrite_str(rest, mode, [c | acc])

  defp encode_unicode_cp(cp) when cp <= 0xFFFF, do: encode_u4(cp)

  defp encode_unicode_cp(cp) do
    adj = cp - 0x10000
    [encode_u4(0xD800 + (adj >>> 10)), encode_u4(0xDC00 + (adj &&& 0x3FF))]
  end

  defp encode_u4(cp) do
    <<?\\, ?u, elem(@hex_digits, cp >>> 12 &&& 0xF), elem(@hex_digits, cp >>> 8 &&& 0xF),
      elem(@hex_digits, cp >>> 4 &&& 0xF), elem(@hex_digits, cp &&& 0xF)>>
  end
end

defimpl ExJSON.Encoder.Iodata, for: Any do
  alias ExJSON.Encoder
  alias ExJSON.Encoder.Helpers
  alias ExJSON.Encoder.JsonEscape
  alias ExJSON.Encoder.Pretty

  # Custom protocol implementations can violate @spec at runtime, so keep the catch-all clause.
  @dialyzer {:nowarn_function, encode_via_protocol: 2}

  def encode_iodata(term, {:pretty, ctx, cfg}) do
    term |> encode_iodata(Pretty.token(cfg)) |> Pretty.embed(ctx, cfg)
  end

  if Code.ensure_loaded?(JSON.Encoder) do
    def encode_iodata(%_{} = struct, opts) do
      case Encoder.impl_for(struct) do
        ExJSON.Encoder.Any ->
          encode_via_json_encoder_or_raise(struct, opts)

        _custom_impl ->
          encode_via_protocol(struct, opts)
      end
    end

    def encode_iodata(term, opts), do: encode_via_protocol(term, opts)

    defp encode_via_json_encoder_or_raise(struct, opts) do
      case JSON.Encoder.impl_for(struct) do
        nil ->
          Encoder.Any.encode(struct)

        _impl ->
          struct
          |> encode_with_json_encoder(opts)
          |> Helpers.validate_custom_utf8_iodata!()
          |> JsonEscape.apply_binary(opts)
      end
    end

    defp encode_with_json_encoder(struct, {:default, cc}) do
      JSON.Encoder.encode(struct, fn val, _enc -> Helpers.encode_iodata(val, cc) end)
    end

    defp encode_with_json_encoder(struct, :default) do
      cc = Helpers.check_pattern()
      JSON.Encoder.encode(struct, fn val, _enc -> Helpers.encode_iodata(val, cc) end)
    end

    defp encode_with_json_encoder(struct, opts) do
      JSON.Encoder.encode(struct, fn val, _enc ->
        ExJSON.Encoder.Options.encode_value(val, opts)
      end)
    end
  else
    def encode_iodata(term, opts), do: encode_via_protocol(term, opts)
  end

  defp encode_via_protocol(term, opts) do
    case Encoder.encode(term) do
      {:ok, encoded} when is_binary(encoded) ->
        encoded
        |> Helpers.validate_custom_utf8!()
        |> JsonEscape.apply_binary(opts)

      {:error, reason} ->
        throw({:ex_json_encode_error, reason})

      other ->
        throw({:ex_json_encode_error, other})
    end
  end
end
