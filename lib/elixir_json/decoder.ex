defprotocol ElixirJSON.Decoder do
  @moduledoc """
  Defines the protocol required for converting raw JSON into Elixir terms
  """

  @doc """
  Returns an atom and an Elixir term
  """
  @spec decode(any) :: {atom, term}
  def decode(bitstring_or_char_list)
end

defmodule ElixirJSON.Decoder.DefaultImplementations do
  @moduledoc false

  require Logger
  import ElixirJSON.Logger

  defimpl ElixirJSON.Decoder, for: BitString do
    @moduledoc """
    JSON Decoder implementation for BitString values
    """

    alias ElixirJSON.Parser, as: Parser

    @doc """
    decodes json in BitString format

    ## Examples

        iex> ElixirJSON.Decoder.decode ""
        {:error, :unexpected_end_of_buffer}

        iex> ElixirJSON.Decoder.decode "face0ff"
        {:error, {:unexpected_token, "face0ff"}}

        iex> ElixirJSON.Decoder.decode "-hello"
        {:error, {:unexpected_token, "-hello"}}

    """
    def decode(bitstring) do
      log(:debug, fn -> "#{__MODULE__}.decode(#{inspect(bitstring)}) starting..." end)

      bitstring
      |> skip_whitespace()
      |> Parser.parse()
      |> case do
        {:error, error_info} ->
          log(:debug, fn ->
            "#{__MODULE__}.decode(#{inspect(bitstring)}) failed with error: #{inspect(error_info)}"
          end)

          {:error, error_info}

        {:ok, value, rest} ->
          finish_decode(bitstring, value, skip_whitespace(rest))
      end
    end

    defp finish_decode(bitstring, value, <<>>) do
      log(:debug, fn ->
        "#{__MODULE__}.decode(#{inspect(bitstring)}) returning {:ok, #{inspect(value)}}"
      end)

      {:ok, value}
    end

    defp finish_decode(bitstring, _value, rest) do
      log(:debug, fn ->
        "#{__MODULE__}.decode(#{inspect(bitstring)}) failed to consume entire buffer: #{inspect(rest)}"
      end)

      {:error, {:unexpected_token, rest}}
    end

    defp skip_whitespace(<<c, rest::binary>>) when c in [?\s, ?\n, ?\r, ?\t],
      do: skip_whitespace(rest)

    defp skip_whitespace(bin), do: bin
  end

  defimpl ElixirJSON.Decoder, for: List do
    @moduledoc """
    JSON Decoder implementation for Charlist values
    """

    alias ElixirJSON.Decoder, as: Decoder

    @doc """
    decodes json in BitString format

    ## Examples

        iex> ElixirJSON.Decoder.decode ""
        {:error, :unexpected_end_of_buffer}

        iex> ElixirJSON.Decoder.decode "face0ff"
        {:error, {:unexpected_token, "face0ff"}}

        iex> ElixirJSON.Decoder.decode "-hello"
        {:error, {:unexpected_token, "-hello"}}

    """
    def decode(charlist) do
      charlist
      |> to_string()
      |> Decoder.decode()
      |> case do
        {:ok, value} ->
          {:ok, value}

        {:error, error_info} when is_binary(error_info) ->
          log(:debug, fn ->
            "#{__MODULE__}.decode(#{inspect(charlist)}} failed with error: #{inspect(error_info)}"
          end)

          {:error, error_info |> to_charlist()}

        {:error, {:unexpected_token, bin}} when is_binary(bin) ->
          log(:debug, fn ->
            "#{__MODULE__}.decode(#{inspect(charlist)}} failed with error: #{inspect(bin)}"
          end)

          {:error, {:unexpected_token, bin |> to_charlist()}}

        e = {:error, error_info} ->
          log(:debug, fn ->
            "#{__MODULE__}.decode(#{inspect(charlist)}} failed with error: #{inspect(e)}"
          end)

          {:error, error_info}
      end
    end
  end
end
