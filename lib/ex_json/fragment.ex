defmodule ExJSON.Fragment do
  @moduledoc """
  Injects already-encoded JSON binaries or iodata into a larger structure without
  decoding and re-encoding it.

  Useful for caching serialized JSON fragments or embedding pre-encoded JSON from
  a database such as PostgreSQL `jsonb`.

  ## Examples

      iex> fragment = ExJSON.Fragment.new(~S({"cached":true}))
      iex> ExJSON.encode!(%{data: fragment})
      ~S({"data":{"cached":true}})

  """

  @type t :: %__MODULE__{encode: (term() -> iodata())}

  defstruct [:encode]

  @doc """
  Wraps pre-encoded JSON `iodata` or a 1-arity encoder function into a fragment.

  Static `iodata` fragments are embedded verbatim under default `:json` escaping,
  while contextual escape modes (`:html_safe`, `:javascript_safe`, and
  `:unicode_safe`) validate UTF-8 and escape string literals inside the fragment.

  When given a 1-arity function, it receives the internal encoder options token
  (`:default` on the default `/1` path or the options tuple on `/2`).
  """
  @spec new(iodata() | (term() -> iodata())) :: t()
  def new(iodata) when is_binary(iodata) or is_list(iodata) do
    %__MODULE__{
      encode: fn
        :default -> iodata
        {:default, _cc} -> iodata
        {:json, _maps, _cc} -> iodata
        opts -> ExJSON.Encoder.JsonEscape.apply_iodata(iodata, opts)
      end
    }
  end

  def new(encode) when is_function(encode, 1) do
    %__MODULE__{
      encode: fn
        {:default, _cc} -> encode.(:default)
        opts -> encode.(opts)
      end
    }
  end
end

defimpl ExJSON.Encoder, for: ExJSON.Fragment do
  def encode(%{encode: encode}) do
    {:ok, IO.iodata_to_binary(encode.(:default))}
  catch
    :throw, {:ex_json_encode_error, reason} -> {:error, reason}
  end

  def typeof(_fragment), do: :fragment
end

defimpl ExJSON.Encoder.Iodata, for: ExJSON.Fragment do
  def encode_iodata(%{encode: encode}, opts) do
    encode.(opts)
  end
end
