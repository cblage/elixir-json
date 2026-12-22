defmodule ExJSON do
  @moduledoc """
  Provides a RFC 8259, ECMA 404, and JSONTestSuite compliant JSON Encoder / Decoder
  """

  require Logger

  import ExJSON.Logger

  alias ExJSON.Decoder
  alias ExJSON.Decoder.UnexpectedEndOfBufferError
  alias ExJSON.Decoder.UnexpectedTokenError
  alias ExJSON.Encoder.Helpers
  alias ExJSON.Encoder.Options, as: EncodeOptions
  alias ExJSON.Formatter
  alias ExJSON.Parser
  alias ExJSON.Parser.Options, as: DecodeOptions

  @vsn "2.0.2"

  @type escape_opt ::
          :json | :html_safe | :javascript_safe | :javascript | :unicode_safe | :unicode
  @type maps_opt :: :naive | :strict
  @type encode_opt ::
          {:escape, escape_opt()}
          | {:maps, maps_opt()}
          | {:pretty, boolean() | Formatter.opts()}
          | {:sort_keys, boolean()}
  @type keys_opt :: :strings | :copy | :atoms | :atoms! | (String.t() -> term())
  @type strings_opt :: :reference | :copy
  @type objects_opt :: :maps | :ordered_objects
  @type floats_opt :: :native | :decimals
  @type duplicate_keys_opt :: :last | :first | :error
  @type max_depth_opt :: :infinity | pos_integer()
  @type decode_opt ::
          {:keys, keys_opt()}
          | {:strings, strings_opt()}
          | {:objects, objects_opt()}
          | {:floats, floats_opt()}
          | {:duplicate_keys, duplicate_keys_opt()}
          | {:max_depth, max_depth_opt()}

  @doc """
  Returns a JSON string representation of the Elixir term.

  ## Options

    * `:escape` - `:json` (default), `:html_safe`, `:javascript_safe`, or `:unicode_safe`.
    * `:maps` - `:naive` (default) or `:strict` (rejects duplicate encoded object keys).
    * `:pretty` - `false` (default), `true`, or a keyword list accepted by `ExJSON.Formatter`.
    * `:sort_keys` - `false` (default) or `true` to sort map and keyword-list object keys in
      ascending lexicographical order for deterministic output (while preserving explicit
      `ExJSON.OrderedObject`, `@derive`, and `ExJSON.Helpers` key order).

  ## Examples

      iex> ExJSON.encode([result: "this will be a JSON result"])
      {:ok, "{\\\"result\\\":\\\"this will be a JSON result\\\"}"}

  """
  @spec encode(term(), [encode_opt()]) :: {:ok, binary()} | {:error, term()}
  def encode(term, opts \\ [])
  def encode(term, []), do: Helpers.encode(term)
  def encode(term, opts), do: EncodeOptions.encode(term, opts)

  @doc """
  Returns a JSON string representation of the Elixir term, raising `ExJSON.Encoder.Error` on
  failure.

  Accepts the same options as `encode/2`.

  ## Examples

      iex> ExJSON.encode!([result: "this will be a JSON result"])
      "{\\\"result\\\":\\\"this will be a JSON result\\\"}"

  """
  @spec encode!(term(), [encode_opt()]) :: binary()
  def encode!(term, opts \\ [])
  def encode!(term, []), do: Helpers.encode!(term)
  def encode!(term, opts), do: EncodeOptions.encode!(term, opts)

  @doc """
  Returns a JSON iodata representation of the Elixir term.

  Accepts the same options as `encode/2`.

  ## Examples

      iex> {:ok, iodata} = ExJSON.encode_to_iodata([result: "this will be a JSON result"])
      iex> IO.iodata_to_binary(iodata)
      "{\\\"result\\\":\\\"this will be a JSON result\\\"}"

  """
  @spec encode_to_iodata(term(), [encode_opt()]) :: {:ok, iodata()} | {:error, term()}
  def encode_to_iodata(term, opts \\ [])
  def encode_to_iodata(term, []), do: Helpers.encode_to_iodata(term)
  def encode_to_iodata(term, opts), do: EncodeOptions.encode_to_iodata(term, opts)

  @doc """
  Returns a JSON iodata representation of the Elixir term, raising `ExJSON.Encoder.Error` on
  failure.

  Accepts the same options as `encode/2`.

  ## Examples

      iex> ExJSON.encode_to_iodata!([result: "this will be a JSON result"]) |> IO.iodata_to_binary()
      "{\\\"result\\\":\\\"this will be a JSON result\\\"}"

  """
  @spec encode_to_iodata!(term(), [encode_opt()]) :: iodata()
  def encode_to_iodata!(term, opts \\ [])
  def encode_to_iodata!(term, []), do: Helpers.encode_to_iodata!(term)
  def encode_to_iodata!(term, opts), do: EncodeOptions.encode_to_iodata!(term, opts)

  @doc """
  Converts a valid JSON string or charlist into an Elixir term.

  ## Options

    * `:keys` - `:strings` (default), `:copy` (copies object keys without copying string values),
      `:atoms`, `:atoms!`, or a 1-arity function transforming each object key string. Avoid
      `:atoms` on untrusted input because atoms are not garbage collected.
    * `:strings` - `:reference` (default) or `:copy` (copies decoded strings so they do not retain
      references to the original input binary).
    * `:objects` - `:maps` (default) or `:ordered_objects` (returns `ExJSON.OrderedObject` structs
      preserving JSON key order).
    * `:floats` - `:native` (default) or `:decimals` (decodes JSON floats into `Decimal` structs
      when `Decimal` is available).
    * `:duplicate_keys` - `:last` (default, last-key-wins), `:first` (first-key-wins, matching
      `Jason` and OTP `:json`), or `:error` (rejects objects containing duplicate keys with
      `{:error, {:duplicate_key, key}}` or `ExJSON.Decoder.Error`).
    * `:max_depth` - `:infinity` (default) or a positive integer capping container (`{}`/`[]`)
      nesting depth; deeper inputs fail with `{:error, {:max_depth_exceeded, limit}}` or
      `ExJSON.Decoder.Error`.

  ## Examples

      iex> ExJSON.decode("{\\\"result\\\":\\\"this will be an Elixir result\\\"}")
      {:ok, Enum.into([{"result", "this will be an Elixir result"}], Map.new)}
  """
  @spec decode(bitstring() | charlist(), [decode_opt()]) :: {:ok, term()} | {:error, term()}
  def decode(input, opts \\ [])
  def decode(binary, []) when is_binary(binary), do: Parser.decode(binary)
  def decode(bitstring_or_char_list, []), do: Decoder.decode(bitstring_or_char_list)

  def decode(input, opts) do
    case DecodeOptions.parse_opts!(opts) do
      :default -> decode(input, [])
      parsed -> DecodeOptions.decode(input, parsed)
    end
  end

  @doc """
  Converts a valid JSON string or charlist into an Elixir term, raising on failure.

  Accepts the same options as `decode/2`.

  ## Examples

      iex> ExJSON.decode!("{\\\"result\\\":\\\"this will be an Elixir result\\\"}")
      Enum.into([{"result", "this will be an Elixir result"}], Map.new)
  """
  @spec decode!(bitstring() | charlist(), [decode_opt()]) :: term()
  def decode!(input, opts \\ [])
  def decode!(binary, []) when is_binary(binary), do: Parser.decode!(binary)

  def decode!(charlist, []) when is_list(charlist) do
    case charlist_to_binary(charlist) do
      {:ok, binary} ->
        decode_charlist!(binary, charlist)

      :error ->
        log(:debug, fn ->
          "#{__MODULE__}.decode!(#{inspect(charlist)}) unexpected token #{inspect(charlist)}"
        end)

        raise UnexpectedTokenError, token: charlist
    end
  end

  def decode!(bitstring_or_custom, []) do
    case decode(bitstring_or_custom) do
      {:ok, value} ->
        log(:debug, fn ->
          "#{__MODULE__}.decode!(#{inspect(bitstring_or_custom)}) was successful: #{inspect(value)}"
        end)

        value

      {:error, {:unexpected_token, tok}} ->
        log(:debug, fn ->
          "#{__MODULE__}.decode!(#{inspect(bitstring_or_custom)}) unexpected token #{inspect(tok)}"
        end)

        raise UnexpectedTokenError, token: tok

      {:error, :unexpected_end_of_buffer} ->
        log(:debug, fn ->
          "#{__MODULE__}.decode!(#{inspect(bitstring_or_custom)}) end of buffer"
        end)

        raise UnexpectedEndOfBufferError

      e ->
        log(:debug, fn ->
          "#{__MODULE__}.decode!(#{inspect(bitstring_or_custom)}) an unknown problem occurred #{inspect(e)}"
        end)

        raise ExJSON.Decoder.Error
    end
  end

  def decode!(input, opts) do
    case DecodeOptions.parse_opts!(opts) do
      :default -> decode!(input, [])
      parsed -> DecodeOptions.decode!(input, parsed)
    end
  end

  defp decode_charlist!(binary, charlist) do
    value = Parser.decode!(binary)

    log(:debug, fn ->
      "#{__MODULE__}.decode!(#{inspect(charlist)}) was successful: #{inspect(value)}"
    end)

    value
  rescue
    e in UnexpectedTokenError ->
      tok_out = if is_binary(e.token), do: to_charlist(e.token), else: e.token

      log(:debug, fn ->
        "#{__MODULE__}.decode!(#{inspect(charlist)}) unexpected token #{inspect(tok_out)}"
      end)

      reraise %{e | token: tok_out}, __STACKTRACE__

    e in UnexpectedEndOfBufferError ->
      log(:debug, fn ->
        "#{__MODULE__}.decode!(#{inspect(charlist)}) end of buffer"
      end)

      reraise e, __STACKTRACE__
  end

  defp charlist_to_binary(charlist) do
    case :unicode.characters_to_binary(charlist) do
      bin when is_binary(bin) -> {:ok, bin}
      _ -> :error
    end
  rescue
    ArgumentError -> :error
  end
end
