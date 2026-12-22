defmodule ExJSON.Parser.SWAR do
  @moduledoc false

  import Bitwise

  alias ExJSON.Parser.Number, as: NumberParser

  # Compile-time-expanded total-`case` SWAR hit dispatchers avoid implicit `badmatch`
  # clauses so BEAM keeps match-context reuse (`bs_start_match4=[:resume]`) with zero
  # `bs_get_tail` allocations on live jump paths.

  defmacro skip_hit(bin, bits, fun, orig, start, len, extra) do
    after_hit = Macro.unique_var(:after_hit, __CALLER__.module)
    call = {fun, [], [after_hit, orig, start, len | extra]}

    quote do
      case unquote(bin) do
        <<_::unquote(bits), unquote(after_hit)::binary>> -> unquote(call)
        _ -> throw(:unexpected_end_of_buffer)
      end
    end
  end

  defmacro dispatch_hit(bin, ok, fun, orig, start, len, extra) do
    quote do
      if unquote(ok) < 0x80808080000000 do
        dispatch_hit_lo(
          unquote(bin),
          unquote(ok),
          unquote(fun),
          unquote(orig),
          unquote(start),
          unquote(len),
          unquote(extra)
        )
      else
        dispatch_hit_hi(
          unquote(bin),
          unquote(ok),
          unquote(fun),
          unquote(orig),
          unquote(start),
          unquote(len),
          unquote(extra)
        )
      end
    end
  end

  defmacro dispatch_hit_lo(bin, ok, fun, orig, start, len, extra) do
    quote do
      cond do
        unquote(ok) < 0x80000000000000 ->
          skip_hit(
            unquote(bin),
            8,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len),
            unquote(extra)
          )

        unquote(ok) < 0x80800000000000 ->
          skip_hit(
            unquote(bin),
            16,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 1,
            unquote(extra)
          )

        unquote(ok) < 0x80808000000000 ->
          skip_hit(
            unquote(bin),
            24,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 2,
            unquote(extra)
          )

        true ->
          skip_hit(
            unquote(bin),
            32,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 3,
            unquote(extra)
          )
      end
    end
  end

  defmacro dispatch_hit_hi(bin, ok, fun, orig, start, len, extra) do
    quote do
      cond do
        unquote(ok) < 0x80808080800000 ->
          skip_hit(
            unquote(bin),
            40,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 4,
            unquote(extra)
          )

        unquote(ok) < 0x80808080808000 ->
          skip_hit(
            unquote(bin),
            48,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 5,
            unquote(extra)
          )

        true ->
          skip_hit(
            unquote(bin),
            56,
            unquote(fun),
            unquote(orig),
            unquote(start),
            unquote(len) + 6,
            unquote(extra)
          )
      end
    end
  end

  # The powers of 10 that are exact in binary64. Index 32 + n holds -(10^n), so the one operation
  # that gives the value also gives its sign, -0.0 included. All elements are floats, so that the
  # compiler knows the type of the result.
  pow10 = for n <- 0..22, do: String.to_float("1.0e#{n}")
  pow10 = pow10 ++ List.duplicate(0.0, 9) ++ Enum.map(pow10, &(-&1))
  pow10 = pow10 |> List.to_tuple() |> Macro.escape()
  int_pow10 = for(n <- 0..17, do: Integer.pow(10, n)) |> List.to_tuple() |> Macro.escape()

  # `n` holds the position after the last byte read (from bit 12), the length of the number up to
  # there (6 bits), 32 for a negative number, and the count of digits after the point (0..22).
  # So 4160 adds one digit before the point, and 4161 adds one digit after it.
  start = quote(do: (n >>> 12) - (n >>> 6 &&& 63))
  exp_state = quote(do: ((n >>> 12) + 1) <<< 7 ||| (n &&& 63))

  # The first `k` bytes of the word are digits, and the byte after them is not a digit.
  last_digits =
    for k <- 1..6 do
      condition = if k < 6, do: quote(do: y >= unquote(0x80000000000000 >>> (8 * k))), else: true
      digits = quote(do: x >>> unquote(56 - 8 * k))
      value = if k > 1, do: quote(do: digits7_value(unquote(digits))), else: digits

      quote do
        unquote(condition) ->
          case bin do
            <<_::unquote(8 * k), rest::binary>> ->
              m = m * unquote(Integer.pow(10, k)) + unquote(value)
              num_frac(rest, m, orig, n + unquote(4161 * k), ctx)

            _ ->
              throw(:unexpected_end_of_buffer)
          end
      end
    end

  number_digits =
    quote do
      # `acc > 0`: a digit after a leading zero is not a part of the number.
      defp num_neg(<<d, rest::binary>>, acc, orig, n, ctx)
           when d in ?0..?9 and acc > 0 and acc <= 57_646_075_230_342_346,
           do: num_neg(rest, acc * 10 + (d - ?0), orig, n + 4160, ctx)

      defp num_neg(<<d, rest::binary>>, acc, orig, n, ctx) when d in ?0..?9 and acc > 0,
        do: num_big(rest, acc, d - ?0, orig, n + 4161, ctx)

      defp num_neg(<<e, rest::binary>>, acc, orig, n, ctx) when e in [?e, ?E],
        do: num_exp(rest, acc, orig, unquote(start), unquote(exp_state), ctx)

      defp num_neg(<<?., d, rest::binary>>, acc, orig, n, ctx) when d in ?0..?9,
        do: num_frac7(rest, acc * 10 + (d - ?0), orig, n + 8321, ctx)

      defp num_neg(rest, acc, orig, n, ctx), do: ret(rest, -acc, orig, n >>> 12, ctx)

      # An integer that is too long for one small integer: `hi`, and then `lo` with up to 17
      # digits, which the low bits of `n` count.
      defp num_big(<<d, rest::binary>>, hi, lo, orig, n, ctx)
           when d in ?0..?9 and (n &&& 31) < 17,
           do: num_big(rest, hi, lo * 10 + (d - ?0), orig, n + 4161, ctx)

      defp num_big(<<d, rest::binary>>, _hi, _lo, orig, n, ctx) when d in ?0..?9 do
        start = unquote(start)
        {val, rest, pos} = NumberParser.parse_big_int(rest, orig, start, (n >>> 12) + 1 - start)
        num_big_end(rest, val, orig, pos, ctx)
      end

      defp num_big(<<e, rest::binary>>, _hi, _lo, orig, n, ctx) when e in [?e, ?E],
        do: num_exp(rest, :long, orig, unquote(start), ((n >>> 12) + 1) <<< 7, ctx)

      defp num_big(<<?., d, rest::binary>>, _hi, _lo, orig, n, ctx) when d in ?0..?9,
        do: num_float(rest, orig, unquote(start), (n >>> 12) + 2, ctx)

      defp num_big(rest, hi, lo, orig, n, ctx) do
        p = elem(unquote(int_pow10), n &&& 31)
        val = if (n &&& 32) == 0, do: hi * p + lo, else: -hi * p - lo
        ret(rest, val, orig, n >>> 12, ctx)
      end

      # parse_big_int/4 returns the rest as a binary, thus a new match context starts here.
      defp num_big_end(<<rest::binary>>, val, orig, pos, ctx),
        do: ret(rest, val, orig, pos, ctx)

      # Up to seven more digits after the point. `x` has the value of each digit, and `y` has the
      # high bit of each byte that is not a digit.
      defp num_frac7(<<w::56, rest::binary>> = bin, m, orig, n, ctx)
           when m <= 57_646_075_229 and (n &&& 31) < 16 do
        x = bxor(w, 0x30303030303030)
        y = band(band(x, 0x7F7F7F7F7F7F7F) + 0x76767676767676 ||| x, 0x80808080808080)

        cond do
          y == 0 ->
            num_frac7(rest, m * 10_000_000 + digits7_value(x), orig, n + 29_127, ctx)

          y < 0x80000000000000 ->
            cond(do: unquote(Enum.concat(last_digits)))

          # The next byte is `e` or `E`.
          band(w, 0xDF000000000000) == 0x45000000000000 ->
            num_frac(bin, m, orig, n, ctx)

          true ->
            ret(bin, m / elem(unquote(pow10), n &&& 63), orig, n >>> 12, ctx)
        end
      end

      defp num_frac7(rest, m, orig, n, ctx), do: num_frac(rest, m, orig, n, ctx)

      defp num_frac(<<d, rest::binary>>, m, orig, n, ctx)
           when d in ?0..?9 and m <= 57_646_075_230_342_346 and (n &&& 31) < 22,
           do: num_frac(rest, m * 10 + (d - ?0), orig, n + 4161, ctx)

      defp num_frac(<<d, rest::binary>>, _m, orig, n, ctx) when d in ?0..?9,
        do: num_float(rest, orig, unquote(start), (n >>> 12) + 1, ctx)

      defp num_frac(<<e, rest::binary>>, m, orig, n, ctx) when e in [?e, ?E],
        do: num_exp(rest, m, orig, unquote(start), unquote(exp_state), ctx)

      # `m` and the power of 10 are exact in binary64, so the division gives the nearest value.
      defp num_frac(rest, m, orig, n, ctx) when m <= 9_007_199_254_740_992,
        do: ret(rest, m / elem(unquote(pow10), n &&& 63), orig, n >>> 12, ctx)

      defp num_frac(rest, m, orig, n, ctx) when (n &&& 31) in 3..18,
        do: ret(rest, NumberParser.long_decimal(m, n &&& 63), orig, n >>> 12, ctx)

      defp num_frac(rest, _m, orig, n, ctx),
        do: num_float(rest, orig, unquote(start), n >>> 12, ctx)
    end

  # In num_exp and num_exp_digits, `n` holds the position (from bit 7), 64 for a negative
  # exponent, 32 for a negative number, and the count of digits after the point. It does not hold
  # the length, because an exponent can have any number of digits. `:long` is a mantissa with too
  # many digits for a small integer: the text of the number is converted.
  number_exponent =
    quote do
      defp num_float(<<d, rest::binary>>, orig, start, pos, ctx) when d in ?0..?9,
        do: num_float(rest, orig, start, pos + 1, ctx)

      defp num_float(<<e, rest::binary>>, orig, start, pos, ctx) when e in [?e, ?E],
        do: num_exp(rest, :long, orig, start, (pos + 1) <<< 7 ||| 1, ctx)

      defp num_float(rest, orig, start, pos, ctx) do
        val = NumberParser.parse_float!(binary_part(orig, start, pos - start), start)
        ret(rest, val, orig, pos, ctx)
      end

      defp num_exp(<<?-, d, rest::binary>>, m, orig, start, n, ctx) when d in ?0..?9,
        do: num_exp_digits(rest, d - ?0, m, orig, start, n + 320, ctx)

      defp num_exp(<<?+, d, rest::binary>>, m, orig, start, n, ctx) when d in ?0..?9,
        do: num_exp_digits(rest, d - ?0, m, orig, start, n + 256, ctx)

      defp num_exp(<<d, rest::binary>>, m, orig, start, n, ctx) when d in ?0..?9,
        do: num_exp_digits(rest, d - ?0, m, orig, start, n + 128, ctx)

      # Always an error: parse_exp_sign/4 throws when no digit comes next.
      defp num_exp(rest, _m, orig, start, n, _ctx),
        do: NumberParser.parse_exp_sign(rest, orig, start, (n >>> 7) - start)

      defp num_exp_digits(<<d, rest::binary>>, e, m, orig, start, n, ctx) when d in ?0..?9 do
        e = if e < 1000, do: e * 10 + (d - ?0), else: e
        num_exp_digits(rest, e, m, orig, start, n + 128, ctx)
      end

      defp num_exp_digits(rest, e, m, orig, start, n, ctx) do
        e = if (n &&& 64) == 0, do: e - (n &&& 31), else: -e - (n &&& 31)

        val =
          cond do
            m > 9_007_199_254_740_992 or e > 22 or e < -22 ->
              NumberParser.parse_exp_float!(orig, start, n >>> 7, n &&& 31)

            e < 0 ->
              m / elem(unquote(pow10), (n &&& 32) - e)

            true ->
              m * elem(unquote(pow10), (n &&& 32) + e)
          end

        ret(rest, val, orig, n >>> 7, ctx)
      end
    end

  @number_functions [number_digits, number_exponent]

  # Defines the number functions of one kind of container. Each name gets the suffix `kind`, and
  # `args` (the arguments of the container) replace `ctx`. Thus a number pushes no stack frame,
  # which is important because garbage collection is about half of the decode time of an input
  # with many numbers. A complete number goes to ret_<kind>(rest, value, orig, pos, args...),
  # which the caller defines.
  defmacro def_number_path(kind, args) do
    unused = Enum.map(args, fn _ -> quote(do: _) end)

    functions =
      Macro.prewalk(@number_functions, fn
        {name, meta, [_ | _] = list} = node ->
          case List.last(list) do
            {:ctx, _, _} -> {:"#{name}_#{kind}", meta, Enum.drop(list, -1) ++ args}
            {:_ctx, _, _} -> {:"#{name}_#{kind}", meta, Enum.drop(list, -1) ++ unused}
            _ -> node
          end

        node ->
          node
      end)

    {:__block__, [], functions}
  end

  # The value of the digits in the low bytes of a word: first in pairs, then in groups of four.
  defmacro digits7_value(w) do
    quote do
      v = unquote(w)
      v = band(v + (v >>> 8) * 10, 0xFF00FF00FF00FF)
      v = v + (v >>> 16) * 100
      band(v, 0xFFFF) + band(v >>> 32, 0xFFFF) * 10_000
    end
  end
end
