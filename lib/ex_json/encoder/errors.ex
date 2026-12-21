defmodule ExJSON.Decoder.Error do
  @moduledoc """
  Thrown when an unknown decoder error happens
  """
  defexception message: "Invalid JSON - unknown error"
end

defmodule ExJSON.Decoder.UnexpectedEndOfBufferError do
  @moduledoc """
  Thrown when the json payload is incomplete
  """
  defexception message: "Invalid JSON - unexpected end of buffer"
end

defmodule ExJSON.Decoder.UnexpectedTokenError do
  @moduledoc """
  Thrown when the json payload is invalid
  """
  defexception token: nil

  @doc """
    Invalid JSON - Unexpected token
  """
  def message(exception) do
    "Invalid JSON - unexpected token >>#{format_token(exception.token)}<<"
  end

  defp format_token(token) when is_binary(token) do
    case :unicode.characters_to_binary(token) do
      ^token -> token
      _ -> inspect(token)
    end
  end

  defp format_token(token) when is_list(token) do
    case :unicode.characters_to_binary(token) do
      bin when is_binary(bin) -> bin
      _ -> inspect(token)
    end
  rescue
    ArgumentError -> inspect(token)
  end

  defp format_token(token) when is_atom(token) or is_number(token), do: to_string(token)
  defp format_token(token), do: inspect(token)
end

defmodule ExJSON.Encoder.Error do
  @moduledoc """
  Thrown when an encoder error happens
  """
  defexception error_info: nil

  @doc """
    Invalid Term
  """
  def message(exception) do
    error_message = "An error occurred while encoding the JSON object"

    if nil != exception.error_info do
      error_message <> " >>#{format_error_info(exception.error_info)}<<"
    else
      error_message
    end
  end

  defp format_error_info(info) when is_binary(info) do
    case :unicode.characters_to_binary(info) do
      ^info -> info
      _ -> inspect(info)
    end
  end

  defp format_error_info({:duplicate_key, key}) do
    "duplicate key: #{format_error_info(key)}"
  end

  defp format_error_info(info) when is_atom(info) or is_number(info), do: to_string(info)
  defp format_error_info(info), do: inspect(info)
end
