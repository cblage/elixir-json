defmodule ExJSON.Decoder.Error do
  @moduledoc """
  Thrown when a decoder semantic or unknown error happens (such as `:duplicate_key` or
  `:max_depth_exceeded`).
  """
  defexception message: "Invalid JSON - unknown error", reason: nil
end

defmodule ExJSON.Decoder.UnexpectedEndOfBufferError do
  @moduledoc """
  Thrown when the json payload is incomplete
  """
  defexception message: "Invalid JSON - unexpected end of buffer", position: nil

  @impl Exception
  def message(%{position: pos}) when is_integer(pos) do
    "Invalid JSON - unexpected end of buffer at position #{pos}"
  end

  def message(%{message: msg}), do: msg
end

defmodule ExJSON.Decoder.UnexpectedTokenError do
  @moduledoc """
  Thrown when the json payload is invalid
  """
  defexception token: nil, position: nil

  @max_token_preview 64

  @doc """
    Invalid JSON - Unexpected token
  """
  @impl Exception
  def message(%{token: token, position: pos}) when is_integer(pos) do
    "Invalid JSON - unexpected token at position #{pos} >>#{format_token(token)}<<"
  end

  def message(exception) do
    "Invalid JSON - unexpected token >>#{format_token(exception.token)}<<"
  end

  @doc false
  @spec token_position(binary(), term()) :: non_neg_integer() | nil
  def token_position(bin, token) when is_binary(bin) and is_binary(token) do
    bin_size = byte_size(bin)
    tok_size = byte_size(token)

    if tok_size <= bin_size and binary_part(bin, bin_size - tok_size, tok_size) == token do
      bin_size - tok_size
    else
      case :binary.match(bin, token) do
        {pos, _len} -> pos
        :nomatch -> nil
      end
    end
  end

  def token_position(bin, token) when is_binary(bin) and is_list(token) do
    case :unicode.characters_to_binary(token) do
      tok_bin when is_binary(tok_bin) -> token_position(bin, tok_bin)
      _ -> nil
    end
  rescue
    ArgumentError -> nil
  end

  def token_position(_bin, _token), do: nil

  defp format_token(token) when is_binary(token) and byte_size(token) <= @max_token_preview do
    case :unicode.characters_to_binary(token) do
      ^token -> token
      _ -> inspect(token)
    end
  end

  defp format_token(token) when is_binary(token) do
    head = binary_part(token, 0, @max_token_preview)

    case :unicode.characters_to_binary(head) do
      ^head -> head <> "..."
      {:incomplete, valid, _} when byte_size(valid) > 0 -> valid <> "..."
      _ -> inspect(head) <> "..."
    end
  end

  defp format_token(token) when is_list(token) do
    case :unicode.characters_to_binary(token) do
      bin when is_binary(bin) -> format_token(bin)
      _ -> inspect(token, limit: 32)
    end
  rescue
    ArgumentError -> inspect(token, limit: 32)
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
  @impl Exception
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
