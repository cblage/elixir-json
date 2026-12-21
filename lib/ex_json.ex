defmodule ExJSON do
  @moduledoc """
  Provides a RFC 7159, ECMA 404, and JSONTestSuite compliant JSON Encoder / Decoder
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

  @vsn "2.0.0"

  @type escape_opt ::
          :json | :html_safe | :javascript_safe | :javascript | :unicode_safe | :unicode
  @type maps_opt :: :naive | :strict
  @type encode_opt ::
          {:escape, escape_opt()}
          | {:maps, maps_opt()}
          | {:pretty, boolean() | Formatter.opts()}
  @type keys_opt :: :strings | :copy | :atoms | :atoms! | (String.t() -> term())
  @type strings_opt :: :reference | :copy
  @type objects_opt :: :maps | :ordered_objects
  @type floats_opt :: :native | :decimals
  @type decode_opt ::
          {:keys, keys_opt()}
          | {:strings, strings_opt()}
          | {:objects, objects_opt()}
          | {:floats, floats_opt()}

  @doc """
  Returns a JSON string representation of the Elixir term.

  ## Options

    * `:escape` - `:json` (default), `:html_safe`, `:javascript_safe`, or `:unicode_safe`.
    * `:maps` - `:naive` (default) or `:strict` (rejects duplicate encoded object keys).
    * `:pretty` - `false` (default), `true`, or a keyword list accepted by `ExJSON.Formatter`.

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

  ## Examples

      iex> ExJSON.decode("{\\\"result\\\":\\\"this will be an Elixir result\\\"}")
      {:ok, Enum.into([{"result", "this will be an Elixir result"}], Map.new)}
  """
  @spec decode(bitstring() | charlist(), [decode_opt()]) :: {atom(), term()}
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

  def decode!(binary, []) when is_binary(binary) do
    value = Parser.decode!(binary)

    log(:debug, fn ->
      "#{__MODULE__}.decode!(#{inspect(binary)}} was sucesfull: #{inspect(value)}"
    end)

    value
  end

  def decode!(bitstring_or_char_list, []) do
    case decode(bitstring_or_char_list) do
      {:ok, value} ->
        log(:debug, fn ->
          "#{__MODULE__}.decode!(#{inspect(bitstring_or_char_list)}} was sucesfull: #{inspect(value)}"
        end)

        value

      {:error, {:unexpected_token, tok}} ->
        log(:debug, fn ->
          "#{__MODULE__}.decode!(#{inspect(bitstring_or_char_list)}) unexpected token #{inspect(tok)}"
        end)

        raise UnexpectedTokenError,
          token: tok,
          position: charlist_error_position(bitstring_or_char_list, tok)

      {:error, :unexpected_end_of_buffer} ->
        log(:debug, fn ->
          "#{__MODULE__}.decode!(#{inspect(bitstring_or_char_list)}) end of buffer"
        end)

        raise UnexpectedEndOfBufferError,
          position: charlist_eof_position(bitstring_or_char_list)

      e ->
        log(:debug, fn ->
          "#{__MODULE__}.decode!(#{inspect(bitstring_or_char_list)}) an unknown problem occurred #{inspect(e)}"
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

  defp charlist_error_position(input, tok) when is_list(input) do
    case :unicode.characters_to_binary(input) do
      bin when is_binary(bin) -> UnexpectedTokenError.token_position(bin, tok)
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp charlist_error_position(_input, _tok), do: nil

  defp charlist_eof_position(input) when is_list(input) do
    case :unicode.characters_to_binary(input) do
      bin when is_binary(bin) -> byte_size(bin)
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  defp charlist_eof_position(_input), do: nil
end
