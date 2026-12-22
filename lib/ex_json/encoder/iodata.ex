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

defimpl ExJSON.Encoder.Iodata, for: Any do
  alias ExJSON.Encoder
  alias ExJSON.Encoder.Helpers

  # Custom protocol implementations can violate @spec at runtime, so keep the catch-all clause.
  @dialyzer {:nowarn_function, encode_via_protocol: 1}
  if Code.ensure_loaded?(JSON.Encoder) do
    alias ExJSON.Encoder.Options

    def encode_iodata(%_{} = struct, opts) do
      case Encoder.impl_for(struct) do
        ExJSON.Encoder.Any ->
          encode_via_json_encoder_or_raise(struct, opts)

        _custom_impl ->
          encode_via_protocol(struct)
      end
    end

    def encode_iodata(term, _opts), do: encode_via_protocol(term)

    defp encode_via_json_encoder_or_raise(struct, opts) do
      case JSON.Encoder.impl_for(struct) do
        nil ->
          Encoder.Any.encode(struct)

        _impl ->
          io = encode_with_json_encoder(struct, opts)
          Helpers.validate_custom_utf8_iodata!(io)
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
      JSON.Encoder.encode(struct, fn val, _enc -> Options.encode_value(val, opts) end)
    end
  else
    def encode_iodata(term, _opts), do: encode_via_protocol(term)
  end

  defp encode_via_protocol(term) do
    case Encoder.encode(term) do
      {:ok, encoded} when is_binary(encoded) ->
        Helpers.validate_custom_utf8!(encoded)

      {:error, reason} ->
        throw({:ex_json_encode_error, reason})

      other ->
        throw({:ex_json_encode_error, other})
    end
  end
end
