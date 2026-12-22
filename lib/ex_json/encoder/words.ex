defmodule ExJSON.Encoder.Words do
  @moduledoc false
  import Bitwise
  import ExJSON.Words

  # The encoder path of a string (see `ExJSON.Words`). `def_escape(:json)` makes the functions for
  # one escape mode, and `json_text(string, string)` is the first of them. It gives iodata, which
  # is the string itself when no byte needs an escape, and throws an error for invalid UTF-8.
  #
  # The frame `fr` is the string in word mode, and [start | string] in slice mode: the slice
  # starts at the position start.
  #
  # The options of `def_escape/2` are for the other escape modes: `special:` has more bytes that
  # need an escape, `lines: true` escapes U+2028 and U+2029, and `ascii: true` escapes each
  # non-ASCII character. A mode with an option has only slices: this is less code for modes that
  # are rare.
  @pos 15
  @high7 0x80808080808080

  # After a slice with fewer bytes, word mode is faster when the next slice is also short.
  @gap 40

  # From this number of bytes, C code validates a text faster when each word has non-ASCII bytes.
  @dense 160

  @short %{?\b => ?b, ?\t => ?t, ?\n => ?n, ?\f => ?f, ?\r => ?r, ?" => ?", ?\\ => ?\\, ?/ => ?/}

  # The two bytes of a short escape as a number, or 0
  @short_int 0..255
             |> Enum.map(fn c -> if @short[c], do: ?\\ <<< 8 ||| @short[c], else: 0 end)
             |> List.to_tuple()
             |> Macro.escape()

  hex = for c <- 0..255, do: c |> Integer.to_string(16) |> String.pad_leading(2, "0")

  # The two hexadecimal digits of a byte as a number
  @hex hex |> Enum.map(&:binary.decode_unsigned/1) |> List.to_tuple() |> Macro.escape()

  escapes =
    for {digits, c} <- hex |> Enum.take(128) |> Enum.with_index() do
      if @short[c], do: <<?\\, @short[c]>>, else: "\\u00" <> digits
    end

  @escape escapes |> List.to_tuple() |> Macro.escape()

  # The same with a line break after it: `\n\n` and `\r\n` are the usual ends of a paragraph.
  @escape_line escapes |> Enum.map(&(&1 <> "\\n")) |> List.to_tuple() |> Macro.escape()

  defmacro def_escape(st, opts \\ []) do
    parts =
      cond do
        opts == [] ->
          slices = slice_mode(st, [dense: name(st, :dense)] ++ slices(st))
          dense = [dense(st), valid(st), valid_escape(st)]
          first_words(st) ++ [slices, dense, escape(st), short(st), word_mode(st)]

        opts[:ascii] ->
          [slices_only(st), ascii_slices(st), unicode_escape(st)]

        true ->
          lines = [end_at: near(st, :utf8), line_at: end_at(st, :escape).(0)]
          [slices_only(st), slice_mode(st, lines ++ slices(st)), html_escape(st)]
      end

    tests = word_tests(st, opts[:special] || [])
    parts = [tests, finish(st), plain_text(st), first_slice(st) | parts]
    one_context({:__block__, [], List.flatten(parts)})
  end

  # ---- The start of a string

  # The first 28 bytes. The words before the first word that is not plain are the start of word
  # mode.
  defp first_words(st) do
    w = vars(4)
    words = for n <- 0..3, do: first_word(st, n, Enum.take(w, n))
    [first_text(st, w), first_text14(st), first_text28(st, w) | words]
  end

  # The code for the word `w` after the words `before`
  defp first(st, w, before) do
    first = name(st, "first#{length(before)}")
    quote(do: unquote(first)(rest, fr, unquote_splicing([w | before])))
  end

  defp first_text(st, w) do
    f = &name(st, &1)

    quote do
      defp unquote(f.(:text))(<<unquote_splicing(words(w)), rest::binary>> = bin, fr) do
        if unquote(f.(:clean28?))(unquote_splicing(w)),
          do: unquote(f.(:text28))(rest, fr, 28),
          else: unquote(f.(:first28))(bin, fr, unquote_splicing(w))
      end

      defp unquote(f.(:text))(<<w1::56, w2::56, rest::binary>> = bin, fr) do
        if unquote(f.(:clean14?))(w1, w2) do
          unquote(f.(:text14))(rest, fr, w1, w2)
        else
          if unquote(f.(:clean7?))(w1),
            do: unquote(skip(st, 7, first(st, quote(do: w2), quote(do: [w1])))),
            else: unquote(f.(:first0))(bin, fr, w1)
        end
      end

      defp unquote(f.(:text))(<<w::56, rest::binary>> = bin, fr) do
        if unquote(f.(:clean7?))(w),
          do: unquote(f.(:text_end1))(rest, fr, w),
          else: unquote(f.(:first0))(bin, fr, w)
      end

      defp unquote(f.(:text))(bin, fr), do: unquote(f.(:text_end0))(bin, fr)
    end
  end

  defp first_text14(st) do
    f = &name(st, &1)

    quote do
      defp unquote(f.(:text14))(<<w::56, rest::binary>> = bin, fr, w1, w2) do
        if unquote(f.(:clean7?))(w),
          do: unquote(f.(:text_end3))(rest, fr, w1, w2, w),
          else: unquote(f.(:first2))(bin, fr, w, w1, w2)
      end

      defp unquote(f.(:text14))(bin, fr, w1, w2), do: unquote(f.(:text_end2))(bin, fr, w1, w2)
    end
  end

  defp first_text28(st, [w1, w2, w3, w4] = w) do
    f = &name(st, &1)

    quote do
      defp unquote(f.(:first28))(<<bin::binary>>, fr, unquote_splicing(w)) do
        # A string of 128 bytes or more that has plain text after these words starts with a slice.
        slice? =
          case bin do
            <<_::224, unquote_splicing(words(vars(6))), _::464, _::binary>> ->
              unquote(clean42?(st, vars(6)))

            _ ->
              false
          end

        cond do
          slice? -> unquote(f.(:start))(bin, [0 | fr])
          not unquote(f.(:clean7?))(w1) -> unquote(f.(:first0))(bin, fr, w1)
          not unquote(f.(:clean7?))(w2) -> unquote(skip(st, 7, first(st, w2, [w1])))
          not unquote(f.(:clean7?))(w3) -> unquote(skip(st, 14, first(st, w3, [w1, w2])))
          true -> unquote(skip(st, 21, first(st, w4, [w1, w2, w3])))
        end
      end
    end
  end

  # The word `w` after n plain words is not plain.
  defp first_word(st, n, before) do
    f = &name(st, &1)
    first = f.("first#{n}")
    ws = Enum.reverse(before)

    quote do
      defp unquote(first)(<<bin::binary>>, fr, w, unquote_splicing(before)) do
        cond do
          (w &&& unquote(@high7)) == 0 ->
            m = unquote(f.(:special7))(w)
            unquote(f.(:special0))(bin, fr, 0, unquote(ws), unquote(pn_at(7 * n, n)), w, m)

          byte_size(fr) < unquote(@dense) ->
            unquote(f.(:utf8))(bin, [0 | fr], unquote(7 * n))

          true ->
            unquote(f.(:dense))(bin, [0 | fr], unquote(7 * n), w)
        end
      end

      defp unquote(f.("text_end#{n}"))(bin, fr, unquote_splicing(before)) do
        unquote(plain_end(st, quote(do: unquote(first)(bin, fr, w, unquote_splicing(before)))))
      end
    end
  end

  # The bytes after `len` plain bytes, which are the start of the first slice
  defp plain_text(st) do
    f = &name(st, &1)
    slice = quote(do: unquote(f.(:first_slice))(bin, fr, len))

    quote do
      defp unquote(f.(:text28))(<<w1::56, w2::56, w3::56, w4::56, rest::binary>> = bin, fr, len) do
        if unquote(f.(:clean28?))(w1, w2, w3, w4),
          do: unquote(f.(:text28))(rest, fr, len + 28),
          else: unquote(slice)
      end

      defp unquote(f.(:text28))(<<w1::56, w2::56, rest::binary>> = bin, fr, len) do
        if unquote(f.(:clean14?))(w1, w2),
          do: unquote(f.(:text7))(rest, fr, len + 14),
          else: unquote(slice)
      end

      defp unquote(f.(:text28))(bin, fr, len), do: unquote(f.(:text7))(bin, fr, len)
    end
  end

  defp first_slice(st) do
    f = &name(st, &1)
    slice = quote(do: unquote(f.(:first_slice))(bin, fr, len))

    last_slice =
      quote do
        _ = w
        unquote(slice)
      end

    quote do
      defp unquote(f.(:text7))(<<w::56, rest::binary>> = bin, fr, len) do
        if unquote(f.(:clean7?))(w),
          do: unquote(f.(:text_end))(rest, fr, len + 7),
          else: unquote(slice)
      end

      defp unquote(f.(:text7))(bin, fr, len), do: unquote(f.(:text_end))(bin, fr, len)

      defp unquote(f.(:text_end))(bin, fr, len), do: unquote(plain_end(st, last_slice))

      defp unquote(f.(:first_slice))(<<bin::binary>>, fr, len),
        do: unquote(f.(:gap))(bin, [0 | fr], len)
    end
  end

  # The last bytes of a string that is plain up to here
  defp plain_end(st, body), do: last_bytes(st, body, quote(do: fr), fn _ -> quote(do: fr) end)

  # ---- Word mode

  defp word_mode(st) do
    f = &name(st, &1)
    ws = vars(16)

    quote do
      defp unquote(f.(:end))(_rest, _fr, o, ws, pn), do: ExJSON.Words.build(pn &&& 255, o, ws)

      # After 56 bytes without an escape: these bytes are the start of a slice.
      defp unquote(f.(:event))(<<bin::binary>>, fr, o, ws, pn) when (pn &&& 0x4000) != 0 do
        len = text_size(pn)
        fr = [(pn >>> unquote(@pos)) - len | fr]
        [before_text(ws, pn) | unquote(f.(:gap))(bin, fr, len)]
      end

      # After 16 words
      defp unquote(f.(:event))(<<bin::binary>>, fr, o, unquote(Enum.reverse(ws)), pn) do
        k = pn &&& 7
        pn = unquote(pn_at(quote(do: pn >>> unquote(@pos))))
        [<<unquote_splicing(words(ws))>> | unquote(state_of_k(st))]
      end

      unquote_splicing(for k <- 0..6, do: state(st, k))
    end
  end

  defp state(st, k) do
    long = :"#{st}_long#{k}"
    o = if k == 0, do: 0, else: quote(do: o)

    at_end = fn code ->
      quote do
        rest = ""
        unquote(code)
      end
    end

    none = call(st, :end, k, o, quote(do: ws), quote(do: pn), 0)
    text = fn n -> at_end.(append(st, k, n, quote(do: w), :end, n, :text)) end
    digits = quote(do: 0x5C7530300000 ||| elem(unquote(@hex), c))

    quote do
      unquote(word_mode(st, k, &special_at(st, k, &1), at_end.(none), text))

      # A control character that has no short escape, or the end of the string
      defp unquote(long)(<<c, rest::binary>>, fr, o, ws, pn) do
        unquote(append(st, k, 6, digits, "", 1, :escape))
      end

      defp unquote(long)(rest, fr, o, ws, pn), do: unquote(none)
    end
  end

  # The byte at index i of the word `w` is the first special byte, or the string ends there.
  defp special_at(st, k, 6), do: skip(st, 6, append(st, k, 6, quote(do: w >>> 8), "", 6, :text))

  defp special_at(st, k, i) do
    text = if i == 0, do: 0, else: quote(do: w >>> unquote(56 - 8 * i))
    escaped = if i == 0, do: quote(do: e), else: quote(do: unquote(text) <<< 16 ||| e)
    o = if k == 0, do: 0, else: quote(do: o)

    long =
      if i == 0,
        do: quote(do: unquote(:"#{st}_long#{k}")(bin, fr, unquote(o), ws, pn)),
        else: skip(st, i, append(st, k, i, text, :_long, i, :text))

    quote do
      e = elem(unquote(@short_int), w >>> unquote(48 - 8 * i) &&& 0x7F)

      if e > 0,
        do: unquote(skip(st, i + 1, append(st, k, i + 2, escaped, "", i + 1, :escape))),
        else: unquote(long)
    end
  end

  # ---- Slice mode

  defp slices(st) do
    finish = name(st, :finish)

    [
      end_at: end_at(st, :escape),
      none: quote(do: unquote(finish)(fr, len)),
      text: &quote(do: unquote(finish)(fr, len + unquote(&1)))
    ]
  end

  # The special byte at index i of the word `w` is the first byte for the function `fun`.
  defp end_at(st, fun),
    do: fn i -> skip(st, i, quote(do: unquote(name(st, fun))(rest, fr, len + unquote(i)))) end

  defp finish(st) do
    finish = name(st, :finish)

    quote do
      defp unquote(finish)([0 | string], _len), do: string
      defp unquote(finish)(_fr, 0), do: []
      defp unquote(finish)([start | string], len), do: binary_part(string, start, len)

      defp unquote(name(st, :bad))(_fr), do: throw({:ex_json_encode_error, :invalid_utf8})
    end
  end

  # Writes `len` bytes of the slice and the escape of n bytes after them. `next` is the code for
  # the text after the escape.
  defp emit(esc, n, next) do
    quote do
      if len == 0 do
        fr = [start + unquote(n) | string]
        [unquote(esc) | unquote(next)]
      else
        fr = [start + len + unquote(n) | string]
        [binary_part(string, start, len), unquote(esc) | unquote(next)]
      end
    end
  end

  # The escape of the byte c
  defp escaped, do: quote(do: elem(unquote(@escape), c))

  # A byte that needs an escape, or the end of the string, after `len` bytes of a slice
  defp escape(st) do
    f = &name(st, &1)
    next = quote(do: unquote(f.(:start))(rest, fr))

    quote do
      defp unquote(f.(:escape))(<<c, rest::binary>>, [start | string], len)
           when len >= unquote(@gap) or len == 0 do
        case rest do
          <<?\n, rest::binary>> ->
            unquote(emit(quote(do: elem(unquote(@escape_line), c)), 2, next))

          _ ->
            unquote(emit(escaped(), 1, next))
        end
      end

      defp unquote(f.(:escape))(<<>>, fr, len), do: unquote(f.(:finish))(fr, len)

      defp unquote(f.(:escape))(<<bin::binary>>, [start | string], len),
        do: [binary_part(string, start, len) | unquote(f.(:short))(bin, string, start + len)]
    end
  end

  # After a short slice: slice mode continues only when the next slice has 42 bytes or more.
  defp short(st) do
    word_mode = quote(do: unquote(:"#{st}0")(bin, string, 0, [], unquote(pn_at(quote(do: pos)))))
    short = &quote(do: unquote(name(st, :short))(unquote(&1), string, pos))

    long_next = fn bytes, esc ->
      bytes = bytes ++ words(vars(6))
      gap = quote(do: [pos + unquote(length(bytes) - 6) | string])

      quote do
        defp unquote(short.(quote(do: <<unquote_splicing(bytes), rest::binary>> = bin))) do
          if unquote(clean42?(st, vars(6))),
            do: [unquote(esc) | unquote(name(st, :gap))(rest, unquote(gap), 42)],
            else: unquote(word_mode)
        end
      end
    end

    quote do
      unquote(long_next.(quote(do: [c, ?\n]), quote(do: elem(unquote(@escape_line), c))))
      unquote(long_next.(quote(do: [c]), escaped()))
      defp unquote(short.(quote(do: bin))), do: unquote(word_mode)
    end
  end

  # C code validates all bytes from this position one time. Then only the special bytes are of
  # interest.
  defp dense(st) do
    f = &name(st, &1)
    words = words(vars(4))

    quote do
      defp unquote(f.(:dense))(<<unquote_splicing(words), _::binary>> = bin, fr, len, w) do
        [start | string] = fr
        size = byte_size(string) - start - len

        if size >= unquote(@dense) and unquote(dense?(vars(4))) do
          text =
            if size == byte_size(string),
              do: string,
              else: binary_part(string, start + len, size)

          if :unicode.characters_to_binary(text) == text,
            do: unquote(f.(:valid))(bin, fr, len),
            else: unquote(f.(:bad))(fr)
        else
          unquote(f.(:utf8_last))(bin, fr, len, w, unquote(f.(:special7))(w))
        end
      end

      defp unquote(f.(:dense))(<<bin::binary>>, fr, len, w),
        do: unquote(f.(:utf8_last))(bin, fr, len, w, unquote(f.(:special7))(w))
    end
  end

  defp valid(st) do
    f = &name(st, &1)
    last = quote(do: unquote(f.(:valid_last))(bin, fr, len, unquote(f.(:special7))(w)))

    special =
      vars(4)
      |> Enum.map(&quote(do: unquote(f.(:special7))(unquote(&1))))
      |> Enum.reduce(&quote(do: unquote(&2) ||| unquote(&1)))

    quote do
      defp unquote(f.(:valid))(<<unquote_splicing(words(vars(4))), rest::binary>> = bin, fr, len) do
        if unquote(special) == 0,
          do: unquote(f.(:valid))(rest, fr, len + 28),
          else: unquote(f.(:valid7))(bin, fr, len)
      end

      defp unquote(f.(:valid))(bin, fr, len), do: unquote(f.(:valid7))(bin, fr, len)

      defp unquote(f.(:valid7))(<<w::56, rest::binary>> = bin, fr, len) do
        m = unquote(f.(:special7))(w)

        if m == 0,
          do: unquote(f.(:valid7))(rest, fr, len + 7),
          else: unquote(f.(:valid_last))(bin, fr, len, m)
      end

      defp unquote(f.(:valid7))(bin, fr, len),
        do: unquote(last_bytes(st, last, quote(do: unquote(f.(:finish))(fr, len))))
    end
  end

  defp valid_escape(st) do
    next = quote(do: unquote(name(st, :valid))(rest, fr, 0))

    quote do
      defp unquote(name(st, :valid_last))(<<bin::binary>>, fr, len, m),
        do: unquote(at_first_bit(quote(do: m), end_at(st, :valid_escape)))

      defp unquote(name(st, :valid_escape))(<<c, rest::binary>>, [start | string], len),
        do: unquote(emit(escaped(), 1, next))

      defp unquote(name(st, :valid_escape))(<<>>, fr, len),
        do: unquote(name(st, :finish))(fr, len)
    end
  end

  # ---- The modes that have only slices

  defp slices_only(st) do
    quote(do: defp(unquote(name(st, :text))(bin, fr), do: unquote(name(st, :text28))(bin, fr, 0)))
  end

  # The special byte is at index i of the word `w`. A slice that starts in this word is short: one
  # binary with its text and the escape is faster than a slice and an escape. `next` is the
  # function for the text after the escape.
  defp near(st, next) do
    far = end_at(st, :escape)

    fn
      6 ->
        far.(6)

      i ->
        text =
          if i == 0,
            do: quote(do: e),
            else: quote(do: (w >>> unquote(56 - 8 * i)) <<< 16 ||| e)

        fr = quote(do: [start + unquote(i + 1) | string])
        rest = skip(st, i + 1, quote(do: unquote(name(st, next))(rest, unquote(fr), 0)))

        quote do
          e = elem(unquote(@short_int), w >>> unquote(48 - 8 * i) &&& 255)

          if e > 0 and len == 0 do
            [start | string] = fr
            [<<unquote(text)::unquote(8 * i + 16)>> | unquote(rest)]
          else
            unquote(far.(i))
          end
        end
    end
  end

  defp html_escape(st) do
    f = &name(st, &1)
    next = quote(do: unquote(f.(:gap))(rest, fr, 0))

    quote do
      defp unquote(f.(:escape))(<<c, rest::binary>>, [start | string], len) when c < 0x80,
        do: unquote(emit(escaped(), 1, next))

      defp unquote(f.(:escape))(<<0x2028::utf8, rest::binary>>, [start | string], len),
        do: unquote(emit("\\u2028", 3, next))

      defp unquote(f.(:escape))(<<0x2029::utf8, rest::binary>>, [start | string], len),
        do: unquote(emit("\\u2029", 3, next))

      defp unquote(f.(:escape))(<<>>, fr, len), do: unquote(f.(:finish))(fr, len)
    end
  end

  # Slices of plain bytes: each other byte needs an escape.
  defp ascii_slices(st) do
    f = &name(st, &1)
    slices = slices(st)
    last = quote(do: unquote(f.(:word_last))(bin, fr, len, w))

    quote do
      defp unquote(f.(:gap))(<<w1::56, w2::56, w3::56, w4::56, rest::binary>> = bin, fr, len) do
        if unquote(f.(:clean28?))(w1, w2, w3, w4),
          do: unquote(f.(:gap))(rest, fr, len + 28),
          else: unquote(f.(:word))(bin, fr, len)
      end

      defp unquote(f.(:gap))(bin, fr, len), do: unquote(f.(:word))(bin, fr, len)

      defp unquote(f.(:word))(<<w::56, rest::binary>> = bin, fr, len) do
        if unquote(f.(:clean7?))(w),
          do: unquote(f.(:word))(rest, fr, len + 7),
          else: unquote(last)
      end

      defp unquote(f.(:word))(bin, fr, len),
        do: unquote(last_bytes(st, last, slices[:none], slices[:text]))

      defp unquote(f.(:word_last))(<<bin::binary>>, fr, len, w) do
        m = unquote(f.(:special7))(w) ||| (w &&& unquote(@high7))
        unquote(at_first_bit(quote(do: m), near(st, :word)))
      end
    end
  end

  defp unicode_escape(st) do
    f = &name(st, &1)
    next = quote(do: unquote(f.(:word))(rest, fr, 0))

    quote do
      defp unquote(f.(:escape))(<<c, rest::binary>>, [start | string], len) when c < 0x80,
        do: unquote(emit(escaped(), 1, next))

      unquote(four_units(st, next))

      defp unquote(f.(:escape))(<<c::utf8, rest::binary>>, [start | string], len)
           when c < 0x10000 do
        esc = <<unquote(unit(quote(do: c)))>>
        n = unquote(size(quote(do: c)))
        unquote(emit(quote(do: esc), quote(do: n), next))
      end

      defp unquote(f.(:escape))(<<c::utf8, rest::binary>>, [start | string], len) do
        high = 0xD7C0 + (c >>> 10)
        low = 0xDC00 ||| (c &&& 0x3FF)
        esc = <<unquote(unit(quote(do: high))), unquote(unit(quote(do: low)))>>
        unquote(emit(quote(do: esc), 4, next))
      end

      defp unquote(f.(:escape))(<<>>, fr, len), do: unquote(f.(:finish))(fr, len)
      defp unquote(f.(:escape))(_bin, fr, _len), do: unquote(f.(:bad))(fr)
    end
  end

  # Four characters that have one \uXXXX escape each
  defp four_units(st, next) do
    cs = vars(4)
    chars = for c <- cs, do: quote(do: unquote(c) :: utf8)
    one_unit = &quote(do: unquote(&1) >= 0x80 and unquote(&1) < 0x10000)
    all? = cs |> Enum.map(one_unit) |> Enum.reduce(&quote(do: unquote(&2) and unquote(&1)))
    size = cs |> Enum.map(&size/1) |> Enum.reduce(&quote(do: unquote(&2) + unquote(&1)))

    quote do
      defp unquote(name(st, :escape))(
             <<unquote_splicing(chars), rest::binary>>,
             [start | string],
             len
           )
           when unquote(all?) do
        esc = <<unquote_splicing(Enum.map(cs, &unit/1))>>
        n = unquote(size)
        unquote(emit(quote(do: esc), quote(do: n), next))
      end
    end
  end

  # The number of bytes of a character from 0x80 to 0xFFFF in UTF-8
  defp size(c), do: quote(do: if(unquote(c) < 0x800, do: 2, else: 3))

  # The \uXXXX escape of a number below 0x10000
  defp unit(c) do
    quote do
      0x5C7500000000 ||| elem(unquote(@hex), unquote(c) >>> 8) <<< 16 |||
        elem(unquote(@hex), unquote(c) &&& 255) :: 48
    end
  end

  # ---- Words

  # True when all bytes of six words are plain
  defp clean42?(st, [w1, w2, w3, w4, w5, w6]) do
    quote do
      unquote(name(st, :clean28?))(unquote(w1), unquote(w2), unquote(w3), unquote(w4)) and
        unquote(name(st, :clean14?))(unquote(w5), unquote(w6))
    end
  end

  defp vars(n), do: for(i <- 1..n, do: Macro.var(:"w#{i}", __MODULE__))
  defp words(vars), do: for(v <- vars, do: quote(do: unquote(v) :: 56))
end
