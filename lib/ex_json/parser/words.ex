defmodule ExJSON.Parser.Words do
  @moduledoc false
  import Bitwise
  import ExJSON.Words

  alias ExJSON.Parser.String, as: StringParser

  # The decoder path for a string that has an escape or a non-ASCII byte (see `ExJSON.Words`).
  # `def_string_path/0` makes its functions in the module of the container loop, thus the match
  # context of the document stays in the registers. The path starts with `str_slow(bin, fr, len)`
  # and ends with `str_ret(rest, value, pos, stack)`, a function of the calling module.
  #
  # The frame `fr` is a list. The data of the string is at its end, before the stack `stk` of the
  # containers:
  #
  #   * [orig, start, acc | stk] for an array element
  #   * [orig, start, key, acc, cnt | stk] for an object value
  #   * [orig, start, :key, acc, cnt | stk] for a key
  #   * [orig, start] for a string outside of a container
  #
  # More elements come in front of these:
  #
  #   * {base, pos}: `base` is the first part of the value, and the text from pos comes after it
  #   * in slice mode, an integer for each slice that ends with an escape: bits 0 to 23 are the
  #     bytes of the escape in the output, bits 24 and 25 their number, bits 26 and 27 half of the
  #     size of the escape in the input, bits 28 to 30 the number of slices before this one, bit
  #     31 is set for a slice of 40 bytes or more, and from bit 32 comes the position after the
  #     escape
  #
  # Eight slices are one append to the base: an append has a fixed cost.
  @pos 15
  @gap 40
  @long 0x80000000

  unescape = %{
    ?" => ?",
    ?\\ => ?\\,
    ?/ => ?/,
    ?b => ?\b,
    ?f => ?\f,
    ?n => ?\n,
    ?r => ?\r,
    ?t => ?\t
  }

  # The byte for the character after `\`: 1 for `u`, and 0 for a character that is not valid there
  @unescape 0..255
            |> Enum.map(&Map.get(Map.put(unescape, ?u, 1), &1, 0))
            |> List.to_tuple()
            |> Macro.escape()

  # The value of a hexadecimal digit, or -1
  @hex 0..255
       |> Enum.map(fn c ->
         case Integer.parse(<<c>>, 16) do
           {digit, ""} -> digit
           _ -> -1
         end
       end)
       |> List.to_tuple()
       |> Macro.escape()

  defmacro def_string_path do
    states = Enum.flat_map(0..6, &[state(&1), unicode_escape(&1)])
    one_context({:__block__, [], [common(), ends() | slices()] ++ states})
  end

  # ---- The start and the end of the path

  defp common do
    quote do
      @compile {:inline, str_base: 1, hex4: 4}
      unquote(word_tests(:str))

      # The number of four hexadecimal digits, or a negative number
      defp hex4(a, b, c, d) do
        v1 = elem(unquote(@hex), a)
        v2 = elem(unquote(@hex), b)
        v3 = elem(unquote(@hex), c)
        v4 = elem(unquote(@hex), d)
        v1 <<< 12 ||| v2 <<< 8 ||| v3 <<< 4 ||| v4
      end

      # Starts at the word that has the first byte that is not plain. `len` plain bytes come
      # before it.
      defp str_slow(<<bin::binary>>, fr, len) do
        cond do
          len == 0 -> str0(bin, fr, 0, [], unquote(pn_at(quote(do: hd(tl(fr))))))
          len < unquote(@gap) -> str_copy(fr, len)
          true -> str_utf8(bin, fr, len)
        end
      end
    end
  end

  defp ends do
    quote do
      defp str_end(<<rest::binary>>, fr, o, ws, pn) do
        val = ExJSON.Words.build(pn &&& 255, o, ws)

        case fr do
          [{base, _} | fr] ->
            str_ret(rest, <<base::binary, val::binary>>, pn >>> unquote(@pos), fr)

          _ ->
            str_ret(rest, val, pn >>> unquote(@pos), fr)
        end
      end

      # Finds the exact error in the string.
      defp str_bad([{_, _} | fr]), do: str_bad(fr)
      defp str_bad([s | fr]) when is_integer(s), do: str_bad(fr)
      defp str_bad([orig, start | _]), do: StringParser.throw_error(orig, start)
    end
  end

  # ---- Word mode

  defp state(k), do: word_mode(:str, k, &special_at(k, &1), quote(do: str_bad(fr)))

  # A \uXXXX escape
  defp unicode_escape(k) do
    str_u = :"str_u#{k}"

    quote do
      defp unquote(str_u)(<<?\\, ?u, a, b, c, d, rest::binary>>, fr, o, ws, pn) do
        code = hex4(a, b, c, d)

        cond do
          code < 0 -> str_bad(fr)
          code < 0x80 -> unquote(append(:str, k, 1, quote(do: code), &run/5, 6, :escape))
          code < 0x800 -> unquote(same_size(k, 2))
          (code &&& 0xF800) != 0xD800 -> unquote(same_size(k, 3))
          code < 0xDC00 -> unquote(surrogate_pair(k))
          true -> str_bad(fr)
        end
      end

      defp unquote(str_u)(_bin, fr, _o, _ws, _pn), do: str_bad(fr)
    end
  end

  defp surrogate_pair(k) do
    quote do
      case rest do
        <<?\\, ?u, a, b, c, d, rest::binary>> ->
          low = hex4(a, b, c, d)

          if (low &&& 0xFC00) == 0xDC00 and low > 0 do
            code = 0x10000 + ((code &&& 0x3FF) <<< 10) + (low &&& 0x3FF)
            unquote(append(:str, k, 4, utf8(4, quote(do: code)), "", 12, :escape))
          else
            str_bad(fr)
          end

        _ ->
          str_bad(fr)
      end
    end
  end

  # The byte at index i of the word is the first special byte.
  defp special_at(k, i) do
    text = if i == 0, do: 0, else: quote(do: w >>> unquote(56 - 8 * i))
    o = if k == 0, do: 0, else: quote(do: o)

    quoted =
      if i == 0,
        do: call(:str, :end, k, o, quote(do: ws), quote(do: pn), 1 <<< @pos),
        else: append(:str, k, i, text, :end, i + 1, :text)

    quote do
      case w >>> unquote(48 - 8 * i) &&& 0xFF do
        ?" -> unquote(skip(:str, i + 1, quoted))
        ?\\ -> unquote(escape_at(k, i, text, o))
        _ -> str_bad(fr)
      end
    end
  end

  # The character after `\` is in the next word.
  defp escape_at(k, 6, text, _o), do: skip(:str, 6, append(:str, k, 6, text, "", 6, :text))

  defp escape_at(k, i, text, o) do
    unescaped = if i == 0, do: quote(do: e), else: quote(do: unquote(text) <<< 8 ||| e)

    long =
      if i == 0,
        do: skip(:str, 0, call(:str, :_u, k, o, quote(do: ws), quote(do: pn), 0)),
        else: skip(:str, i, append(:str, k, i, text, :_u, i, :text))

    quote do
      e = elem(unquote(@unescape), w >>> unquote(40 - 8 * i) &&& 0xFF)

      if e > 1,
        do: unquote(skip(:str, i + 2, append(:str, k, i + 1, unescaped, "", i + 2, :escape))),
        else: unquote(long)
    end
  end

  # The character `code` has n bytes in UTF-8. The next escape is in the same step when its
  # character has also n bytes.
  defp same_size(k, n) do
    one = utf8(n, quote(do: code))
    both = quote(do: unquote(one) <<< unquote(8 * n) ||| unquote(utf8(n, quote(do: code2))))

    quote do
      code2 =
        case rest do
          <<?\\, ?u, a, b, c, d, _::binary>> -> hex4(a, b, c, d)
          _ -> -1
        end

      if unquote(size?(n, quote(do: code2))) do
        <<_::48, rest::binary>> = rest
        unquote(append(:str, k, 2 * n, both, &run/5, 12, :escape))
      else
        unquote(append(:str, k, n, one, "", 6, :escape))
      end
    end
  end

  defp size?(2, c), do: quote(do: unquote(c) >= 0x80 and unquote(c) < 0x800)
  defp size?(3, c), do: quote(do: unquote(c) >= 0x800 and (unquote(c) &&& 0xF800) != 0xD800)

  # One more \uXXXX comes directly after this one, or it does not.
  defp run(k, o, ws, pn, add) do
    quote do
      case rest do
        <<?\\, ?u, _::binary>> -> unquote(call(:str, :_u, k, o, ws, pn, add))
        _ -> unquote(call(:str, "", k, o, ws, pn, add))
      end
    end
  end

  # The n bytes of the character c in UTF-8 as a number
  defp utf8(2, c),
    do: quote(do: 0xC080 ||| (unquote(c) &&& 0x7C0) <<< 2 ||| (unquote(c) &&& 0x3F))

  defp utf8(3, c) do
    quote do
      0xE08080 ||| (unquote(c) &&& 0xF000) <<< 4 ||| (unquote(c) &&& 0xFC0) <<< 2 |||
        (unquote(c) &&& 0x3F)
    end
  end

  defp utf8(4, c) do
    quote do
      0xF0808080 ||| (unquote(c) &&& 0x1C0000) <<< 6 ||| (unquote(c) &&& 0x3F000) <<< 4 |||
        (unquote(c) &&& 0xFC0) <<< 2 ||| (unquote(c) &&& 0x3F)
    end
  end

  # ---- Slice mode

  defp slices do
    slices = slice_mode(:str, end_at: &end_at/1, none: quote(do: str_bad(fr)))
    [slices, events(), slice_end(), escape(), unicode_escape(), push(), copy(), joins()]
  end

  defp end_at(i) do
    quote do
      case w >>> unquote(48 - 8 * i) &&& 0xFF do
        ?" -> unquote(skip(:str, i + 1, quote(do: str_slice(rest, fr, len + unquote(i)))))
        ?\\ -> unquote(skip(:str, i, quote(do: str_escape(rest, fr, len + unquote(i)))))
        _ -> str_bad(fr)
      end
    end
  end

  # From word mode to slice mode, or to an empty list of words
  defp events do
    ws = Macro.generate_arguments(16, __MODULE__)
    words = for v <- ws, do: quote(do: unquote(v) :: 56)

    quote do
      # The first append to the empty binary makes a binary with free space for the next appends.
      defp str_base([{base, _} | fr]), do: {base, fr}
      defp str_base(fr), do: {<<>>, fr}

      # After 56 bytes without an escape: these bytes are the start of a slice.
      defp str_event(<<bin::binary>>, fr, o, ws, pn) when (pn &&& 0x4000) != 0 do
        val = before_text(ws, pn)
        len = text_size(pn)
        pos = (pn >>> unquote(@pos)) - len

        case fr do
          [{base, _} | fr] -> str_gap(bin, [{<<base::binary, val::binary>>, pos} | fr], len)
          _ -> str_gap(bin, [{val, pos} | fr], len)
        end
      end

      # After 16 words: appends them to the base.
      defp str_event(<<bin::binary>>, fr, o, unquote(Enum.reverse(ws)), pn) do
        {base, fr} = str_base(fr)
        fr = [{<<base::binary, unquote_splicing(words)>>, 0} | fr]
        k = pn &&& 7
        pn = unquote(pn_at(quote(do: pn >>> unquote(@pos))))
        unquote(state_of_k(:str))
      end
    end
  end

  defp slice_end do
    quote do
      defp str_slice(<<rest::binary>>, [orig, start | _] = fr, len) when is_binary(orig),
        do: str_ret(rest, binary_part(orig, start, len), start + len + 1, fr)

      defp str_slice(<<rest::binary>>, fr, len) do
        [{val, pos} | fr] = str_join(fr, len)
        str_ret(rest, val, pos + 1, fr)
      end
    end
  end

  defp escape do
    quote do
      # After two short slices, word mode is faster than slices.
      defp str_escape(<<?\\, c, rest::binary>>, fr, len)
           when len >= unquote(@gap) or len == 0
           when is_tuple(hd(fr))
           when (hd(fr) &&& unquote(@long)) != 0 do
        case elem(unquote(@unescape), c) do
          0 ->
            str_bad(fr)

          1 ->
            str_escape_u(rest, fr, len)

          e ->
            case rest do
              <<?\\, ?n, rest::binary>> ->
                str_push(rest, fr, len + 4, 0xA000000 ||| e <<< 8 ||| ?\n)

              _ ->
                str_push(rest, fr, len + 2, 0x5000000 ||| e)
            end
        end
      end

      defp str_escape(_bin, fr, len), do: str_copy(fr, len)
    end
  end

  defp unicode_escape do
    quote do
      defp str_escape_u(<<a, b, c, d, rest::binary>>, fr, len) do
        code = hex4(a, b, c, d)

        cond do
          code < 0x80 or (code &&& 0xF800) == 0xD800 ->
            str_copy(fr, len)

          code < 0x800 ->
            str_push(rest, fr, len + 6, 0xE000000 ||| unquote(utf8(2, quote(do: code))))

          true ->
            str_push(rest, fr, len + 6, 0xF000000 ||| unquote(utf8(3, quote(do: code))))
        end
      end

      defp str_escape_u(_rest, fr, _len), do: str_bad(fr)
    end
  end

  defp push do
    quote do
      # Adds a slice with the escape after it. The two have `len` bytes in the input.
      defp str_push(<<rest::binary>>, fr, len, seg) do
        seg = if len >= unquote(@gap), do: seg ||| unquote(@long), else: seg

        case fr do
          [s | _] when is_integer(s) ->
            seg = ((s >>> 32) + len) <<< 32 ||| (s &&& 0x70000000) + 0x10000000 ||| seg

            if (s &&& 0x70000000) == 0x60000000,
              do: str_gap(rest, str_join8([seg | fr], 0), 0),
              else: str_gap(rest, [seg | fr], 0)

          [{_base, pos} | _] ->
            str_gap(rest, [(pos + len) <<< 32 ||| seg | fr], 0)

          [_orig, start | _] ->
            str_gap(rest, [(start + len) <<< 32 ||| seg | fr], 0)
        end
      end
    end
  end

  defp copy do
    quote do
      # Continues in word mode, after a slice of `len` bytes or at the start of a short slice.
      defp str_copy(fr, len) do
        len = if len >= unquote(@gap), do: len, else: 0
        fr = if len > 0 or is_integer(hd(fr)), do: str_join(fr, len), else: fr

        {orig, pos} =
          case fr do
            [{_base, pos}, orig | _] -> {orig, pos}
            [orig, start | _] -> {orig, start}
          end

        <<_::binary-size(^pos), bin::binary>> = orig
        str0(bin, fr, 0, [], unquote(pn_at(quote(do: pos))))
      end
    end
  end

  # Appends the slices of the frame and `len` more bytes to the base.
  defp joins do
    last = [quote(do: binary_part(orig, last, len) :: binary)]

    by_number =
      for n <- 1..7, clause <- quote(do: (unquote(n - 1) -> unquote(:"str_join#{n}")(fr, len))) do
        clause
      end

    quote do
      defp str_join([s | _] = fr, len) when is_integer(s) do
        case s >>> 28 &&& 7 do
          unquote(by_number)
        end
      end

      defp str_join(fr, len), do: str_join0(fr, len)

      unquote_splicing(for n <- 0..7, do: join(:"str_join#{n}", n, last))
      unquote(join(:str_join8, 8, []))
    end
  end

  # The function that appends n slices with their escapes, and then `last`
  defp join(name, n, last) do
    seg = fn i -> Macro.var(:"s#{i}", __MODULE__) end
    at = fn i -> if i == 0, do: quote(do: pos), else: Macro.var(:"p#{i}", __MODULE__) end

    frame =
      &Enum.reduce(1..n//1, &1, fn i, rest -> quote(do: [unquote(seg.(i)) | unquote(rest)]) end)

    positions = for i <- 1..n//1, do: quote(do: unquote(at.(i)) = unquote(seg.(i)) >>> 32)
    parts = Enum.flat_map(1..n//1, &slice(seg.(&1), at.(&1 - 1), at.(&1))) ++ last

    quote do
      defp unquote(name)(unquote(frame.(quote(do: [{base, pos} | [orig | _] = fr]))), len) do
        unquote_splicing(positions)
        last = unquote(at.(n))
        [{<<base::binary, unquote_splicing(parts)>>, last + len} | fr]
      end

      defp unquote(name)(unquote(frame.(quote(do: [orig, pos | _] = fr))), len) do
        unquote_splicing(positions)
        last = unquote(at.(n))
        [{<<unquote_splicing(parts)>>, last + len} | fr]
      end
    end
  end

  # The text from one position to the escape before the next one, and the output of the escape
  defp slice(seg, from, to) do
    quote do
      [
        binary_part(
          orig,
          unquote(from),
          unquote(to) - (unquote(seg) >>> 25 &&& 6) - unquote(from)
        ) :: binary,
        unquote(seg) &&& 0xFFFFFF :: size(unquote(seg) >>> 21 &&& 24)
      ]
    end
  end
end
