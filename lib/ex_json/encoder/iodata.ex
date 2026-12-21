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
  @dialyzer {:nowarn_function, encode_iodata: 2}
  def encode_iodata(term, _opts) do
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
