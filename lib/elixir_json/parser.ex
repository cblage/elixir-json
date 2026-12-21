defmodule ElixirJSON.Parser do
  @moduledoc """
  Implements a JSON Parser for Bitstring values
  """

  import Bitwise

  alias ElixirJSON.Parser.Array, as: ArrayParser
  alias ElixirJSON.Parser.Number, as: NumberParser
  alias ElixirJSON.Parser.Object, as: ObjectParser
  alias ElixirJSON.Parser.String, as: StringParser

  # Borrow-free 56-bit (7-byte) SWAR constants fit inside a 60-bit BEAM fixnum.
  @low7 0x7F7F7F7F7F7F7F
  @high7 0x80808080808080
  @add60_7 0x60606060606060
  @quot7 0x22222222222222
  @bslh7 0x5C5C5C5C5C5C5C

  @doc """
  parses a valid JSON value, returns its elixir representation

  ## Examples

      iex> ElixirJSON.Parser.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ElixirJSON.Parser.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ElixirJSON.Parser.parse "-hello"
      {:error, {:unexpected_token, "-hello"}}

      iex> ElixirJSON.Parser.parse "129245"
      {:ok, 129245, ""}

      iex> ElixirJSON.Parser.parse "7.something"
      {:ok, 7, ".something"}

      iex> ElixirJSON.Parser.parse "-88.22suffix"
      {:ok, -88.22, "suffix"}

      iex> ElixirJSON.Parser.parse "-12e4and then some"
      {:ok, -1.2e+5, "and then some"}

      iex> ElixirJSON.Parser.parse "7842490016E-12-and more"
      {:ok, 7.842490016e-3, "-and more"}

      iex> ElixirJSON.Parser.parse "null"
      {:ok, nil, ""}

      iex> ElixirJSON.Parser.parse "false"
      {:ok, false, ""}

      iex> ElixirJSON.Parser.parse "true"
      {:ok, true, ""}

      iex> ElixirJSON.Parser.parse "\\\"7.something\\\""
      {:ok, "7.something", ""}

      iex> ElixirJSON.Parser.parse "\\\"-88.22suffix\\\" foo bar"
      {:ok, "-88.22suffix", " foo bar"}

      iex> ElixirJSON.Parser.parse "\\\"star -> \\\\u272d <- star\\\""
      {:ok, "star -> ✭ <- star", ""}

      iex> ElixirJSON.Parser.parse "[]"
      {:ok, [], ""}

      iex> ElixirJSON.Parser.parse "[\\\"foo\\\", 1, 2, 1.5] lala"
      {:ok, ["foo", 1, 2, 1.5], " lala"}

      iex> ElixirJSON.Parser.parse "{\\\"result\\\": \\\"this will be a elixir result\\\"} lalal"
      {:ok, Enum.into([{"result", "this will be a elixir result"}], Map.new), " lalal"}
  """
  def parse(bin) when is_binary(bin) do
    run_partial(bin, &parse_value_strict(&1, &1, 0))
  end

  def parse(bitstring), do: {:error, {:unexpected_token, bitstring}}

  @doc false
  @spec decode(binary) :: {:ok, term} | {:error, term}
  def decode(bin) when is_binary(bin) do
    {val, rest, _pos} = parse_value(bin, bin, 0)
    finish_decode(rest, val)
  catch
    :throw, reason -> {:error, reason}
  end

  def decode(bitstring), do: {:error, {:unexpected_token, bitstring}}

  @doc false
  @spec decode!(binary) :: term
  def decode!(bin) when is_binary(bin) do
    {val, rest, _pos} = parse_value(bin, bin, 0)
    finish_decode!(rest, val)
  catch
    :throw, :unexpected_end_of_buffer ->
      raise ElixirJSON.Decoder.UnexpectedEndOfBufferError

    :throw, {:unexpected_token, token} ->
      raise ElixirJSON.Decoder.UnexpectedTokenError, token: token
  end

  @doc false
  def parse_array(<<?[, rest::binary>> = bin) do
    run_partial(bin, fn _ -> ArrayParser.parse_arr_start(rest, bin, 1) end)
  end

  def parse_array(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse_array(other), do: {:error, {:unexpected_token, other}}

  @doc false
  def parse_object(<<?{, rest::binary>> = bin) do
    run_partial(bin, fn _ -> ObjectParser.parse_obj_start(rest, bin, 1) end)
  end

  def parse_object(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse_object(other), do: {:error, {:unexpected_token, other}}

  @doc false
  def parse_string(<<?", rest::binary>> = bin) do
    run_partial(bin, fn _ -> scan_str_ret(rest, bin, 1, 0) end)
  end

  def parse_string(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse_string(other), do: {:error, {:unexpected_token, other}}

  @doc false
  def parse_number(bin), do: NumberParser.parse_token(bin)

  defp run_partial(bin, fun) do
    {val, rest, _pos} = fun.(bin)
    {:ok, val, rest}
  catch
    :throw, reason -> {:error, reason}
  end

  defp finish_decode(<<ws, rest::binary>>, val) when ws in [?\s, ?\n, ?\r, ?\t],
    do: finish_decode(rest, val)

  defp finish_decode(<<>>, val), do: {:ok, val}
  defp finish_decode(other, _val), do: {:error, {:unexpected_token, other}}

  defp finish_decode!(<<ws, rest::binary>>, val) when ws in [?\s, ?\n, ?\r, ?\t],
    do: finish_decode!(rest, val)

  defp finish_decode!(<<>>, val), do: val

  defp finish_decode!(other, _val),
    do: raise(ElixirJSON.Decoder.UnexpectedTokenError, token: other)

  # Top-level value dispatch (parse_value skips leading whitespace; parse_value_strict does not).
  defp parse_value(<<ws, rest::binary>>, orig, pos) when ws in [?\s, ?\n, ?\r, ?\t],
    do: parse_value(rest, orig, pos + 1)

  defp parse_value(bin, orig, pos), do: parse_value_strict(bin, orig, pos)

  defp parse_value_strict(<<?", rest::binary>>, orig, pos),
    do: scan_str_ret(rest, orig, pos + 1, 0)

  defp parse_value_strict(<<?{, rest::binary>>, orig, pos),
    do: ObjectParser.parse_obj_start(rest, orig, pos + 1)

  defp parse_value_strict(<<?[, rest::binary>>, orig, pos),
    do: ArrayParser.parse_arr_start(rest, orig, pos + 1)

  defp parse_value_strict(<<?t, ?r, ?u, ?e, rest::binary>>, _orig, pos), do: {true, rest, pos + 4}

  defp parse_value_strict(<<?f, ?a, ?l, ?s, ?e, rest::binary>>, _orig, pos),
    do: {false, rest, pos + 5}

  defp parse_value_strict(<<?n, ?u, ?l, ?l, rest::binary>>, _orig, pos), do: {nil, rest, pos + 4}

  defp parse_value_strict(<<?-, ?0, rest::binary>>, orig, pos),
    do: NumberParser.parse_neg_zero(rest, orig, pos)

  defp parse_value_strict(<<?-, d, rest::binary>>, orig, pos) when d in ?1..?9,
    do: NumberParser.parse_neg_int(rest, d - ?0, orig, pos, 2)

  defp parse_value_strict(<<?0, rest::binary>>, orig, pos),
    do: NumberParser.parse_zero(rest, orig, pos)

  defp parse_value_strict(<<d, rest::binary>>, orig, pos) when d in ?1..?9,
    do: NumberParser.parse_pos_int(rest, d - ?0, orig, pos, 1)

  defp parse_value_strict(<<>>, _orig, _pos), do: throw(:unexpected_end_of_buffer)
  defp parse_value_strict(other, _orig, _pos), do: throw({:unexpected_token, other})

  defp scan_str_ret(<<w::56, rest::binary>> = bin, orig, start, len) do
    if (w &&& @high7) == 0 do
      if (w + @add60_7 &&& bxor(w, @quot7) + @low7 &&& bxor(w, @bslh7) + @low7 &&& @high7) ==
           @high7 do
        scan_str_ret(rest, orig, start, len + 7)
      else
        scan_str_ret_tail(bin, orig, start, len)
      end
    else
      scan_str_ret_tail(bin, orig, start, len)
    end
  end

  defp scan_str_ret(bin, orig, start, len), do: scan_str_ret_tail(bin, orig, start, len)

  defp scan_str_ret_tail(<<c, rest::binary>>, orig, start, len)
       when c >= 0x20 and c < 0x80 and c != ?" and c != ?\\,
       do: scan_str_ret_tail(rest, orig, start, len + 1)

  defp scan_str_ret_tail(<<c, _::binary>> = bin, orig, start, len) when c >= 0x80,
    do: StringParser.scan_utf8(bin, orig, start, len)

  defp scan_str_ret_tail(<<?", rest::binary>>, orig, start, len),
    do: {binary_part(orig, start, len), rest, start + len + 1}

  defp scan_str_ret_tail(<<?\\, rest::binary>>, orig, start, len),
    do: StringParser.scan_escaped(rest, orig, start, len)

  defp scan_str_ret_tail(<<>>, _orig, _start, _len), do: throw(:unexpected_end_of_buffer)
  defp scan_str_ret_tail(other, _orig, _start, _len), do: throw({:unexpected_token, other})
end
