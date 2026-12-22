defmodule ExJSON.Parser.Number do
  @moduledoc """
  Implements a JSON Number Parser for Bitstring values
  """

  import Bitwise

  alias ExJSON.Parser

  @pow5 List.to_tuple(for k <- 0..18, do: Integer.pow(5, k))
  # Index k holds 2^-(51 + k), and index 32 + k holds the same factor with a minus sign.
  @scale for(k <- 0..18, do: 1 / Integer.pow(2, k + 51))
         |> then(&(&1 ++ List.duplicate(0.0, 13) ++ Enum.map(&1, fn s -> -s end)))
         |> List.to_tuple()

  @doc """
  parses a valid JSON numerical value, returns its elixir numerical representation

  ## Examples

      iex> ExJSON.Parser.Number.parse ""
      {:error, :unexpected_end_of_buffer}

      iex> ExJSON.Parser.Number.parse "face0ff"
      {:error, {:unexpected_token, "face0ff"}}

      iex> ExJSON.Parser.Number.parse "-hello"
      {:error, {:unexpected_token, "hello"}}

      iex> ExJSON.Parser.Number.parse "129245"
      {:ok, 129245, ""}

      iex> ExJSON.Parser.Number.parse "7.something"
      {:ok, 7, ".something"}

      iex> ExJSON.Parser.Number.parse "7.4566something"
      {:ok, 7.4566, "something"}

      iex> ExJSON.Parser.Number.parse "-88.22suffix"
      {:ok, -88.22, "suffix"}

      iex> ExJSON.Parser.Number.parse "-12e4and then some"
      {:ok, -1.2e+5, "and then some"}

      iex> ExJSON.Parser.Number.parse "7842490016E-12-and more"
      {:ok, 7.842490016e-3, "-and more"}
  """
  defdelegate parse(json), to: Parser, as: :parse_number

  @doc false
  def parse_token(<<?-, ?0, rest::binary>> = bin) do
    run_number(fn -> parse_neg_zero(rest, bin, 0) end)
  end

  def parse_token(<<?-, d, rest::binary>> = bin) when d in ?1..?9 do
    run_number(fn -> parse_neg_int(rest, d - ?0, bin, 0, 2) end)
  end

  def parse_token(<<?-, rest::binary>>) do
    if rest == <<>>,
      do: {:error, :unexpected_end_of_buffer},
      else: {:error, {:unexpected_token, rest}}
  end

  def parse_token(<<?0, rest::binary>> = bin) do
    run_number(fn -> parse_zero(rest, bin, 0) end)
  end

  def parse_token(<<d, rest::binary>> = bin) when d in ?1..?9 do
    run_number(fn -> parse_pos_int(rest, d - ?0, bin, 0, 1) end)
  end

  def parse_token(<<>>), do: {:error, :unexpected_end_of_buffer}
  def parse_token(other), do: {:error, {:unexpected_token, other}}

  @doc false
  def parse_zero(<<?., d, rest::binary>>, orig, start) when d in ?0..?9,
    do: parse_frac(rest, orig, start, 3)

  def parse_zero(<<e, rest::binary>>, orig, start) when e in [?e, ?E],
    do: parse_int_exp(rest, orig, start, 1, e)

  def parse_zero(rest, _orig, start), do: {0, rest, start + 1}

  @doc false
  def parse_neg_zero(<<?., d, rest::binary>>, orig, start) when d in ?0..?9,
    do: parse_frac(rest, orig, start, 4)

  def parse_neg_zero(<<e, rest::binary>>, orig, start) when e in [?e, ?E],
    do: parse_int_exp(rest, orig, start, 2, e)

  def parse_neg_zero(rest, _orig, start), do: {0, rest, start + 2}

  @doc false
  def parse_pos_int(<<d, rest::binary>>, acc, orig, start, len)
      when d in ?0..?9 and len < 18,
      do: parse_pos_int(rest, acc * 10 + (d - ?0), orig, start, len + 1)

  def parse_pos_int(<<d, rest::binary>>, _acc, orig, start, len) when d in ?0..?9,
    do: parse_big_int(rest, orig, start, len + 1)

  def parse_pos_int(<<?., d, rest::binary>>, _acc, orig, start, len) when d in ?0..?9,
    do: parse_frac(rest, orig, start, len + 2)

  def parse_pos_int(<<e, rest::binary>>, _acc, orig, start, len) when e in [?e, ?E],
    do: parse_int_exp(rest, orig, start, len, e)

  def parse_pos_int(rest, acc, _orig, start, len), do: {acc, rest, start + len}

  @doc false
  def parse_neg_int(<<d, rest::binary>>, acc, orig, start, len)
      when d in ?0..?9 and len < 19,
      do: parse_neg_int(rest, acc * 10 + (d - ?0), orig, start, len + 1)

  def parse_neg_int(<<d, rest::binary>>, _acc, orig, start, len) when d in ?0..?9,
    do: parse_big_int(rest, orig, start, len + 1)

  def parse_neg_int(<<?., d, rest::binary>>, _acc, orig, start, len) when d in ?0..?9,
    do: parse_frac(rest, orig, start, len + 2)

  def parse_neg_int(<<e, rest::binary>>, _acc, orig, start, len) when e in [?e, ?E],
    do: parse_int_exp(rest, orig, start, len, e)

  def parse_neg_int(rest, acc, _orig, start, len), do: {-acc, rest, start + len}

  @doc false
  def parse_big_int(<<d, rest::binary>>, orig, start, len) when d in ?0..?9,
    do: parse_big_int(rest, orig, start, len + 1)

  def parse_big_int(<<?., d, rest::binary>>, orig, start, len) when d in ?0..?9,
    do: parse_frac(rest, orig, start, len + 2)

  def parse_big_int(<<e, rest::binary>>, orig, start, len) when e in [?e, ?E],
    do: parse_int_exp(rest, orig, start, len, e)

  def parse_big_int(rest, orig, start, len),
    do: {:erlang.binary_to_integer(binary_part(orig, start, len)), rest, start + len}

  @doc false
  def parse_frac(<<d, rest::binary>>, orig, start, len) when d in ?0..?9,
    do: parse_frac(rest, orig, start, len + 1)

  def parse_frac(<<e, rest::binary>>, orig, start, len) when e in [?e, ?E],
    do: parse_exp_sign(rest, orig, start, len + 1)

  def parse_frac(rest, orig, start, len),
    do: {parse_float!(binary_part(orig, start, len), start), rest, start + len}

  @doc false
  def parse_exp_sign(<<s, d, rest::binary>>, orig, start, len)
      when s in [?+, ?-] and d in ?0..?9,
      do: parse_exp_digits(rest, orig, start, len + 2)

  def parse_exp_sign(<<d, rest::binary>>, orig, start, len) when d in ?0..?9,
    do: parse_exp_digits(rest, orig, start, len + 1)

  def parse_exp_sign(<<>>, _orig, _start, _len), do: throw(:unexpected_end_of_buffer)

  def parse_exp_sign(<<s>>, _orig, _start, _len) when s in [?+, ?-],
    do: throw(:unexpected_end_of_buffer)

  def parse_exp_sign(other, _orig, _start, _len), do: throw({:unexpected_token, other})

  @doc false
  def parse_int_exp(<<s, d, rest::binary>>, orig, start, int_len, e)
      when s in [?+, ?-] and d in ?0..?9,
      do: parse_int_exp_digits(rest, orig, start, int_len, 2, e)

  def parse_int_exp(<<d, rest::binary>>, orig, start, int_len, e) when d in ?0..?9,
    do: parse_int_exp_digits(rest, orig, start, int_len, 1, e)

  def parse_int_exp(<<>>, _orig, _start, _int_len, _e), do: throw(:unexpected_end_of_buffer)

  def parse_int_exp(<<s>>, _orig, _start, _int_len, _e) when s in [?+, ?-],
    do: throw(:unexpected_end_of_buffer)

  def parse_int_exp(other, _orig, _start, _int_len, _e), do: throw({:unexpected_token, other})

  @doc false
  def parse_float!(num_bin, pos) do
    :erlang.binary_to_float(num_bin)
  rescue
    ArgumentError -> throw({:unexpected_token, num_bin, pos})
  end

  @doc false
  def parse_float!(num_bin, raw_token, pos) do
    :erlang.binary_to_float(num_bin)
  rescue
    ArgumentError -> throw({:unexpected_token, raw_token, pos})
  end

  # The value nearest to m / 10^k, where `k` is the low 5 bits of `sign_frac` and 32 is the sign.
  # :erlang.binary_to_float/1 is much slower. This is a long division of m by 5^k, 17 bits at a
  # time, so that no step needs a big integer. `q * 2^51` and `b` are exact in binary64, thus
  # their sum is the only operation that rounds (the factor is a power of 2). A remainder sets
  # the last bit of `b`, so that the sum is not a tie between two floats when the quotient is not.
  @doc false
  def long_decimal(m, sign_frac)
      when m in 9_007_199_254_740_993..0x7FFFFFFFFFFFFFF and is_integer(sign_frac) do
    d = elem(@pow5, sign_frac &&& 31)
    scale = elem(@scale, sign_frac)
    q = div(m, d)
    r = rem(m, d) <<< 17
    b2 = div(r, d)
    r = rem(r, d) <<< 17
    b1 = div(r, d)
    r = rem(r, d) <<< 17
    b0 = div(r, d)
    r = rem(r, d)
    b = (b2 <<< 17 ||| b1) <<< 17 ||| b0
    b = if r == 0, do: b, else: b ||| 1
    (q * 2_251_799_813_685_248.0 + b) * scale
  end

  # The number between `start` and `pos` has an exponent. :erlang.binary_to_float/1 needs a point,
  # so a mantissa without digits after the point (`frac` is 0) gets ".0".
  @doc false
  def parse_exp_float!(orig, start, pos, 0) do
    len = pos - start
    token = binary_part(orig, start, len)
    int_len = exp_index(token, len - 1)
    exp = binary_part(token, int_len, len - int_len)
    parse_float!(<<binary_part(token, 0, int_len)::binary, ".0", exp::binary>>, token, start)
  end

  def parse_exp_float!(orig, start, pos, _frac),
    do: parse_float!(binary_part(orig, start, pos - start), start)

  defp exp_index(token, i) when i > 0,
    do: if(:binary.at(token, i) in [?e, ?E], do: i, else: exp_index(token, i - 1))

  defp run_number(fun) do
    {val, rest, _pos} = fun.()
    {:ok, val, rest}
  catch
    :throw, {:unexpected_token, token, _pos} -> {:error, {:unexpected_token, token}}
    :throw, reason -> {:error, reason}
  end

  defp parse_exp_digits(<<d, rest::binary>>, orig, start, len) when d in ?0..?9,
    do: parse_exp_digits(rest, orig, start, len + 1)

  defp parse_exp_digits(rest, orig, start, len),
    do: {parse_float!(binary_part(orig, start, len), start), rest, start + len}

  defp parse_int_exp_digits(<<d, rest::binary>>, orig, start, int_len, exp_len, e)
       when d in ?0..?9,
       do: parse_int_exp_digits(rest, orig, start, int_len, exp_len + 1, e)

  defp parse_int_exp_digits(rest, orig, start, int_len, exp_len, e) do
    int_part = binary_part(orig, start, int_len)
    exp_part = binary_part(orig, start + int_len + 1, exp_len)
    total_len = int_len + 1 + exp_len
    raw_token = binary_part(orig, start, total_len)
    val = parse_float!(<<int_part::binary, ?., ?0, e, exp_part::binary>>, raw_token, start)
    {val, rest, start + total_len}
  end
end
