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
  alias ExJSON.Encoder.Options

  def encode_iodata(term, :default) do
    encode_via_protocol(term)
  end

  def encode_iodata(term, {:default, _cc}) do
    encode_via_protocol(term)
  end

  def encode_iodata(term, opts) do
    case Encoder.impl_for(term) do
      ExJSON.Encoder.Any when is_struct(term) ->
        Encoder.Any.encode(term)

      ExJSON.Encoder.Any ->
        term |> Kernel.inspect() |> Options.encode_string_iodata(opts)

      _custom_impl ->
        encode_via_protocol(term)
    end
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
