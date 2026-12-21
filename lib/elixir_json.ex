defmodule ElixirJSON do
  @moduledoc """
  Provides a RFC 7159, ECMA 404, and JSONTestSuite compliant JSON Encoder / Decoder
  """

  require Logger

  import ElixirJSON.Logger

  alias ElixirJSON.Decoder
  alias ElixirJSON.Encoder.Helpers
  alias ElixirJSON.Parser

  @vsn "1.0.2"

  @doc """
  Returns a JSON string representation of the Elixir term

  ## Examples

      iex> ElixirJSON.encode([result: "this will be a JSON result"])
      {:ok, "{\\\"result\\\":\\\"this will be a JSON result\\\"}"}

  """
  @spec encode(term) :: {:ok, binary} | {:error, term}
  defdelegate encode(term), to: Helpers

  @doc """
  Returns a JSON string representation of the Elixir term, raises errors when something bad happens

  ## Examples

      iex> ElixirJSON.encode!([result: "this will be a JSON result"])
      "{\\\"result\\\":\\\"this will be a JSON result\\\"}"

  """
  @spec encode!(term) :: binary
  defdelegate encode!(term), to: Helpers

  @doc """
  Returns a JSON iodata representation of the Elixir term

  ## Examples

      iex> {:ok, iodata} = ElixirJSON.encode_to_iodata([result: "this will be a JSON result"])
      iex> IO.iodata_to_binary(iodata)
      "{\\\"result\\\":\\\"this will be a JSON result\\\"}"

  """
  @spec encode_to_iodata(term) :: {:ok, iodata} | {:error, term}
  defdelegate encode_to_iodata(term), to: Helpers

  @doc """
  Returns a JSON iodata representation of the Elixir term, raises errors when something bad happens

  ## Examples

      iex> ElixirJSON.encode_to_iodata!([result: "this will be a JSON result"]) |> IO.iodata_to_binary()
      "{\\\"result\\\":\\\"this will be a JSON result\\\"}"

  """
  @spec encode_to_iodata!(term) :: iodata
  defdelegate encode_to_iodata!(term), to: Helpers

  @doc """
  Converts a valid JSON string into an Elixir term

  ## Examples

      iex> ElixirJSON.decode("{\\\"result\\\":\\\"this will be an Elixir result\\\"}")
      {:ok, Enum.into([{"result", "this will be an Elixir result"}], Map.new)}
  """
  @spec decode(bitstring) :: {atom, term}
  @spec decode(charlist) :: {atom, term}
  def decode(binary) when is_binary(binary), do: Parser.decode(binary)
  def decode(bitstring_or_char_list), do: Decoder.decode(bitstring_or_char_list)

  @doc """
  Converts a valid JSON string into an Elixir term, raises errors when something bad happens

  ## Examples

      iex> ElixirJSON.decode!("{\\\"result\\\":\\\"this will be an Elixir result\\\"}")
      Enum.into([{"result", "this will be an Elixir result"}], Map.new)
  """
  @spec decode!(bitstring) :: term
  @spec decode!(charlist) :: term
  def decode!(binary) when is_binary(binary) do
    value = Parser.decode!(binary)

    log(:debug, fn ->
      "#{__MODULE__}.decode!(#{inspect(binary)}} was sucesfull: #{inspect(value)}"
    end)

    value
  end

  def decode!(bitstring_or_char_list) do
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

        raise ElixirJSON.Decoder.UnexpectedTokenError, token: tok

      {:error, :unexpected_end_of_buffer} ->
        log(:debug, fn ->
          "#{__MODULE__}.decode!(#{inspect(bitstring_or_char_list)}) end of buffer"
        end)

        raise ElixirJSON.Decoder.UnexpectedEndOfBufferError

      e ->
        log(:debug, fn ->
          "#{__MODULE__}.decode!(#{inspect(bitstring_or_char_list)}) an unknown problem occurred #{inspect(e)}"
        end)

        raise ElixirJSON.Decoder.Error
    end
  end
end
