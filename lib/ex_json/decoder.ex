defprotocol ExJSON.Decoder do
  @moduledoc """
  Defines the protocol required for converting raw JSON into Elixir terms
  """

  @doc """
  Returns an atom and an Elixir term
  """
  @spec decode(any()) :: {:ok, term()} | {:error, term()}
  def decode(bitstring_or_char_list)
end

defmodule ExJSON.Decoder.DefaultImplementations do
  @moduledoc false

  require Logger
  import ExJSON.Logger

  defimpl ExJSON.Decoder, for: BitString do
    @moduledoc """
    JSON Decoder implementation for BitString values
    """

    alias ExJSON.Parser, as: Parser

    @doc """
    Decodes JSON in charlist format

    ## Examples

        iex> ExJSON.Decoder.decode(~c"")
        {:error, :unexpected_end_of_buffer}

        iex> ExJSON.Decoder.decode(~c"face0ff")
        {:error, {:unexpected_token, ~c"face0ff"}}

        iex> ExJSON.Decoder.decode(~c"-hello")
        {:error, {:unexpected_token, ~c"-hello"}}

    """
    def decode(bitstring) do
      log(:debug, fn -> "#{__MODULE__}.decode(#{inspect(bitstring)}) starting..." end)

      case Parser.decode(bitstring) do
        {:ok, value} ->
          log(:debug, fn ->
            "#{__MODULE__}.decode(#{inspect(bitstring)}) returning {:ok, #{inspect(value)}}"
          end)

          {:ok, value}

        {:error, error_info} ->
          log(:debug, fn ->
            "#{__MODULE__}.decode(#{inspect(bitstring)}) failed with error: #{inspect(error_info)}"
          end)

          {:error, error_info}
      end
    end
  end

  defimpl ExJSON.Decoder, for: List do
    @moduledoc """
    JSON Decoder implementation for Charlist values
    """

    alias ExJSON.Decoder, as: Decoder

    @doc """
    Decodes JSON in charlist format

    ## Examples

        iex> ExJSON.Decoder.decode(~c"")
        {:error, :unexpected_end_of_buffer}

        iex> ExJSON.Decoder.decode(~c"face0ff")
        {:error, {:unexpected_token, ~c"face0ff"}}

        iex> ExJSON.Decoder.decode(~c"-hello")
        {:error, {:unexpected_token, ~c"-hello"}}

    """
    def decode(charlist) do
      case charlist_to_binary(charlist) do
        {:ok, binary} ->
          binary |> Decoder.decode() |> format_charlist_result(charlist)

        :error ->
          log(:debug, fn ->
            "#{__MODULE__}.decode(#{inspect(charlist)}) failed with invalid charlist"
          end)

          {:error, {:unexpected_token, charlist}}
      end
    end

    defp format_charlist_result({:ok, value}, _charlist), do: {:ok, value}

    defp format_charlist_result({:error, error_info}, charlist) when is_binary(error_info) do
      log(:debug, fn ->
        "#{__MODULE__}.decode(#{inspect(charlist)}) failed with error: #{inspect(error_info)}"
      end)

      {:error, to_charlist(error_info)}
    end

    defp format_charlist_result({:error, {:unexpected_token, bin}}, charlist)
         when is_binary(bin) do
      log(:debug, fn ->
        "#{__MODULE__}.decode(#{inspect(charlist)}) failed with error: #{inspect(bin)}"
      end)

      {:error, {:unexpected_token, to_charlist(bin)}}
    end

    defp format_charlist_result({:error, error_info} = err, charlist) do
      log(:debug, fn ->
        "#{__MODULE__}.decode(#{inspect(charlist)}) failed with error: #{inspect(err)}"
      end)

      {:error, error_info}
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
end
