defmodule ExJSON.Words do
  @moduledoc false
  import Bitwise

  # The common part of the two string paths, `ExJSON.Parser.Words` and `ExJSON.Encoder.Words`.
  # Their macros use the functions of this module to make code that reads a string with an escape
  # or a non-ASCII byte in words of 7 bytes. A word is a small integer, thus a step allocates no
  # big number.
  #
  # Word mode copies the string: `o` has the last k bytes of the output, and `ws` has the complete
  # words before them, the last word first. k is a part of the function name, thus all shifts are
  # constant. `pn` has these numbers:
  #
  #   * bits 0 to 2: k, only for the functions that have no k in the name
  #   * bits 3 to 7: the number of words in `ws`; bit 7 is set after 16 words
  #   * bits 8 to 14: 8 plus the number of bytes after the last escape; bit 14 is set after 56
  #     bytes
  #   * from bit 15: the position in the input
  #
  # Slice mode reads the string in place: `len` bytes have no escape and are valid UTF-8.
  #
  # `fr` is the frame of the string, and each of the two modules has its own form for it. `st` is
  # the first part of the function names. A special byte is `"`, `\`, a control character, or one
  # of the bytes that the caller adds. A plain byte is an ASCII byte that is not special.
  @pos 15
  @clean 256
  @no_count bnot(0x7F00)
  @event 0x4080
  @high7 0x80808080808080

  # ---- The output of word mode

  # Builds a binary from `ws` and `o`. `nk` is n * 8 + k, where n is the number of words in `ws`.
  # All sizes are constant for less than 8 words, thus the JIT makes no call to C code.
  for n <- 0..16 do
    vars = Macro.generate_arguments(n, __MODULE__)
    words = for v <- vars, do: quote(do: unquote(v) :: 56)

    if n < 8 do
      for k <- 0..6 do
        o = if k == 0, do: quote(do: _o), else: quote(do: o)
        tail = if k == 0, do: [], else: [quote(do: o :: unquote(8 * k))]

        def build(unquote(8 * n + k), unquote(o), unquote(Enum.reverse(vars))),
          do: <<unquote_splicing(words ++ tail)>>
      end
    else
      def build(nk, o, unquote(Enum.reverse(vars))),
        do: <<unquote_splicing(words), o::size((nk - unquote(8 * n)) * 8)>>
    end
  end

  # The output in `ws` without the bytes after the last escape
  def before_text(ws, pn) do
    n = pn >>> 3 &&& 31
    size = 7 * n + (pn &&& 7) - text_size(pn)
    cut(ws, n - div(size, 7), size)
  end

  # The number of bytes after the last escape
  def text_size(pn), do: (pn >>> 8 &&& 127) - 8

  # The first `size` bytes: `drop` words are not complete in them.
  defp cut([w | ws], 1, size) do
    n = div(size, 7)
    k = size - 7 * n
    build(8 * n + k, w >>> (56 - 8 * k), ws)
  end

  defp cut([_ | ws], drop, size), do: cut(ws, drop - 1, size)

  # ---- Parts of the generated code

  def name(st, part), do: :"#{st}_#{part}"

  # The code of a string path has variables from two modules: this gives them one context.
  def one_context(code) do
    Macro.prewalk(code, fn
      {name, meta, context} when is_atom(name) and is_atom(context) -> {name, meta, __MODULE__}
      other -> other
    end)
  end

  # `pn` for the start of word mode at `pos`, which is a number or code
  def pn_at(pos, words \\ 0)

  def pn_at(pos, words) when is_integer(pos),
    do: (pos <<< @pos) + (8 + 7 * words) * @clean + 8 * words

  def pn_at(pos, 0), do: quote(do: (unquote(pos) <<< unquote(@pos)) + unquote(8 * @clean))

  # Appends the j bytes of t to the output, then continues in `to`: :end, the name of a state (""
  # for the main state), or a function that makes the code. `adv` more bytes of the input are
  # read; they are the same bytes when `kind` is :text.
  def append(st, k, j, t, to, adv, kind) do
    {pn, add} =
      case kind do
        :text -> {quote(do: pn), (adv <<< @pos) + adv * @clean}
        :escape -> {quote(do: pn &&& unquote(@no_count)), (adv <<< @pos) + 8 * @clean}
      end

    if k + j < 7 do
      o = if k == 0, do: t, else: quote(do: o <<< unquote(8 * j) ||| unquote(t))
      call(st, to, k + j, o, quote(do: ws), pn, add)
    else
      full_word(st, k, k + j - 7, t, to, pn, add + 8)
    end
  end

  # t completes a word, and its last r bytes are the start of the next word.
  defp full_word(st, k, r, t, to, pn, add) do
    full = if r == 0, do: quote(do: t), else: quote(do: t >>> unquote(8 * r))
    full = if k == 0, do: full, else: quote(do: o <<< unquote(8 * (7 - k)) ||| unquote(full))
    o = if r == 0, do: 0, else: quote(do: t &&& unquote((1 <<< (8 * r)) - 1))

    if to == :end do
      quote do
        t = unquote(t)
        unquote(call(st, to, r, o, quote(do: [unquote(full) | ws]), pn, add))
      end
    else
      quote do
        t = unquote(t)
        ws = [unquote(full) | ws]
        o = unquote(o)
        pn = unquote(pn) + unquote(add)

        if (pn &&& unquote(@event)) == 0,
          do: unquote(call(st, to, r, quote(do: o), quote(do: ws), quote(do: pn), 0)),
          else: unquote(name(st, :event))(rest, fr, o, ws, pn + unquote(r))
      end
    end
  end

  def call(_st, to, k, o, ws, pn, add) when is_function(to), do: to.(k, o, ws, pn, add)

  def call(st, to, k, o, ws, pn, add) do
    {fun, add} = if to == :end, do: {name(st, :end), add + k}, else: {:"#{st}#{to}#{k}", add}
    pn = if add == 0, do: pn, else: quote(do: unquote(pn) + unquote(add))
    quote(do: unquote(fun)(rest, fr, unquote(o), unquote(ws), unquote(pn)))
  end

  # Continues in the main state for the number k, with an empty list of words.
  def state_of_k(st) do
    clauses =
      for k <- 0..6 do
        o = if k == 0, do: 0, else: quote(do: o &&& unquote((1 <<< (8 * k)) - 1))
        quote(do: (unquote(k) -> unquote(:"#{st}#{k}")(bin, fr, unquote(o), [], pn)))
      end

    quote do
      case k do
        unquote(Enum.concat(clauses))
      end
    end
  end

  # `rest` is `bin` without its first bytes.
  def skip(_st, 0, body) do
    quote do
      rest = bin
      unquote(body)
    end
  end

  def skip(st, bytes, body) do
    quote do
      case bin do
        <<_::unquote(8 * bytes), rest::binary>> -> unquote(body)
        _ -> unquote(name(st, :bad))(fr)
      end
    end
  end

  # The code `at.(i)`, where i is the index of the byte with the first bit of m
  def at_first_bit(m, at) do
    quote do
      if unquote(m) >= 0x8000000000 do
        cond do
          unquote(m) >= 0x80000000000000 -> unquote(at.(0))
          unquote(m) >= 0x800000000000 -> unquote(at.(1))
          true -> unquote(at.(2))
        end
      else
        cond do
          unquote(m) >= 0x80000000 -> unquote(at.(3))
          unquote(m) >= 0x800000 -> unquote(at.(4))
          unquote(m) >= 0x8000 -> unquote(at.(5))
          true -> unquote(at.(6))
        end
      end
    end
  end

  # The last 1 to 6 bytes of the input as the word `w`, with zero bytes after them. `text.(n)` is
  # the code for n bytes that are all plain, and `none` is the code for no bytes.
  def last_bytes(st, body, none, text \\ nil) do
    clauses =
      for n <- 6..1//-1 do
        body =
          quote do
            w = w <<< unquote(56 - 8 * n)
            unquote(body)
          end

        # Spaces before the last n bytes of a word
        pad = (0x20202020202020 >>> (8 * n)) <<< (8 * n)
        plain? = quote(do: unquote(name(st, :clean7?))(w ||| unquote(pad)))

        body =
          if text,
            do: quote(do: if(unquote(plain?), do: unquote(text.(n)), else: unquote(body))),
            else: body

        quote(do: (<<w::unquote(8 * n)>> -> unquote(body)))
      end

    quote do
      case bin do
        unquote(
          quote(do: (<<>> -> unquote(none))) ++
            Enum.concat(clauses) ++ quote(do: (_ -> unquote(none)))
        )
      end
    end
  end

  # ---- The tests of a word

  # `more` has the special bytes of the caller.
  def word_tests(st, more \\ []) do
    clean7? = name(st, :clean7?)
    clean14? = name(st, :clean14?)
    clean28? = name(st, :clean28?)
    special7 = name(st, :special7)
    clean = &clean_bits(&1, more)
    var = &Macro.var(&1, __MODULE__)
    [w, low, w1, w2, w3, w4] = Enum.map([:w, :low, :w1, :w2, :w3, :w4], var)

    quote do
      @compile {:inline,
                [
                  {unquote(clean7?), 1},
                  {unquote(clean14?), 2},
                  {unquote(clean28?), 4},
                  {unquote(special7), 1}
                ]}

      # True when all bytes are plain
      defp unquote(clean7?)(w), do: (unquote(clean.(w)) &&& unquote(@high7)) == unquote(@high7)

      defp unquote(clean14?)(w1, w2) do
        (unquote(clean.(w1)) &&& unquote(clean.(w2)) &&& unquote(@high7)) == unquote(@high7)
      end

      defp unquote(clean28?)(w1, w2, w3, w4) do
        (unquote(clean.(w1)) &&& unquote(clean.(w2)) &&& unquote(clean.(w3)) &&&
           unquote(clean.(w4)) &&& unquote(@high7)) == unquote(@high7)
      end

      # The high bit of each special byte
      defp unquote(special7)(w) do
        low = w &&& 0x7F7F7F7F7F7F7F
        bxor((unquote(clean.(low)) ||| w) &&& unquote(@high7), unquote(@high7))
      end
    end
  end

  # All seven high bits are set only when all bytes of the word are plain. For a byte b < 0x80,
  # bxor(b, 2) is below 0x21 only when b is a control character or `"`, thus one addition tests
  # both. The lowest byte >= 0x80 gets no carry, and one of the first two terms does not have its
  # high bit.
  defp clean_bits(w, more) do
    for byte <- [?\\ | more],
        reduce: quote(do: bxor(unquote(w), 0x02020202020202) + 0x5F5F5F5F5F5F5F) do
      bits ->
        quote do
          unquote(bits) &&&
            bxor(unquote(w), unquote(byte * 0x01010101010101)) + 0x7F7F7F7F7F7F7F
        end
    end
  end

  # True when each of the words has a non-ASCII byte
  def dense?(words) do
    words
    |> Enum.map(&quote(do: (unquote(&1) &&& unquote(@high7)) != 0))
    |> Enum.reduce(&quote(do: unquote(&2) and unquote(&1)))
  end

  # ---- Word mode

  # The functions of word mode for one k. `special_at.(i)` makes the code for a special byte at
  # index i of the word `w`. `none` and `text` are for `last_bytes/4`.
  def word_mode(st, k, special_at, none, text \\ nil) do
    main = :"#{st}#{k}"
    special = :"#{st}_special#{k}"
    utf8 = :"#{st}_utf8_#{k}"
    go = fn n, value -> skip(st, n, append(st, k, n, value, "", n, :text)) end
    at_special = quote(do: unquote(special)(bin, fr, o, ws, pn, w, m))

    quote do
      defp unquote(main)(<<w::56, rest::binary>> = bin, fr, o, ws, pn) do
        if unquote(name(st, :clean7?))(w),
          do: unquote(append(st, k, 7, quote(do: w), "", 7, :text)),
          else: unquote(utf8)(bin, fr, o, ws, pn, w)
      end

      defp unquote(main)(bin, fr, o, ws, pn) do
        unquote(last_bytes(st, quote(do: unquote(utf8)(bin, fr, o, ws, pn, w)), none, text))
      end

      defp unquote(special)(<<bin::binary>>, fr, o, ws, pn, w, m) do
        unquote(at_first_bit(quote(do: m), special_at))
      end

      defp unquote(utf8)(<<bin::binary>>, fr, o, ws, pn, w) do
        if w >= 0xE0000000000000 do
          unquote(multi_byte(st, go, []))
        else
          m = unquote(name(st, :special7))(w)
          h = w &&& unquote(@high7)

          if m > h,
            do: unquote(at_special),
            else: unquote(before_special(st, go, at_special))
        end
      end
    end
  end

  # ---- Slice mode

  # The functions of slice mode. The options are code, or functions that make code:
  #
  #   * `end_at.(i)`: a special byte is at index i of the word `w`
  #   * `none:`, `text:`: for `last_bytes/4`
  #   * `line_at:`: U+2028 or U+2029 is at the start of `w`; without it, these are normal
  #     characters
  #   * `dense:`: the name of a function that gets a text in which each word has a non-ASCII byte
  def slice_mode(st, opts) do
    utf8 = name(st, :utf8)
    go = fn n, _ -> skip(st, n, quote(do: unquote(utf8)(rest, fr, len + unquote(n)))) end

    # Four words: the first of them that is not plain
    in_words =
      quote do
        cond do
          not unquote(name(st, :clean7?))(w1) -> unquote(utf8)(bin, fr, len)
          not unquote(name(st, :clean7?))(w2) -> unquote(go.(7, nil))
          not unquote(name(st, :clean7?))(w3) -> unquote(go.(14, nil))
          true -> unquote(go.(21, nil))
        end
      end

    start = if opts[:dense], do: [slice_start(st, opts[:dense], in_words)], else: []
    slices = [plain_slice(st, go, in_words), utf8_slice(st, go, opts), utf8_last(st, go, opts)]
    {:__block__, [], start ++ slices}
  end

  # The start of a slice after an escape
  defp slice_start(st, dense, in_words) do
    start = name(st, :start)
    dense? = dense?(for n <- [:w1, :w2, :w3, :w4], do: Macro.var(n, __MODULE__))

    quote do
      defp unquote(start)(<<w1::56, w2::56, w3::56, w4::56, rest::binary>> = bin, fr) do
        len = 0

        cond do
          unquote(name(st, :clean28?))(w1, w2, w3, w4) -> unquote(name(st, :gap))(rest, fr, 28)
          unquote(dense?) -> unquote(dense)(bin, fr, len, w1)
          true -> unquote(in_words)
        end
      end

      defp unquote(start)(bin, fr), do: unquote(name(st, :utf8))(bin, fr, 0)
    end
  end

  defp plain_slice(st, go, in_words) do
    gap = name(st, :gap)
    ascii = name(st, :ascii)
    utf8 = name(st, :utf8)

    quote do
      defp unquote(gap)(<<w1::56, w2::56, w3::56, w4::56, rest::binary>> = bin, fr, len) do
        if unquote(name(st, :clean28?))(w1, w2, w3, w4),
          do: unquote(gap)(rest, fr, len + 28),
          else: unquote(in_words)
      end

      defp unquote(gap)(bin, fr, len), do: unquote(utf8)(bin, fr, len)

      # After one word of plain bytes: steps of 28 bytes only when two more words are plain
      defp unquote(ascii)(<<w1::56, w2::56, rest::binary>> = bin, fr, len) do
        if unquote(name(st, :clean7?))(w1) do
          if unquote(name(st, :clean7?))(w2),
            do: unquote(gap)(rest, fr, len + 14),
            else: unquote(go.(7, nil))
        else
          unquote(utf8)(bin, fr, len)
        end
      end

      defp unquote(ascii)(bin, fr, len), do: unquote(utf8)(bin, fr, len)
    end
  end

  defp utf8_slice(st, go, opts) do
    special7 = name(st, :special7)
    utf8 = name(st, :utf8)
    last = name(st, :utf8_last)
    line_at = opts[:line_at]
    three = multi_byte(st, go, line_at: line_at, large: line_at == nil)
    two = two_byte_word(st, go, line_at == nil)
    at_end = quote(do: unquote(last)(bin, fr, len, w, unquote(special7)(w)))

    quote do
      defp unquote(utf8)(<<w::56, rest::binary>> = bin, fr, len) do
        if w >= 0xE0000000000000 do
          unquote(sample(opts[:dense], three))
        else
          m = unquote(special7)(w)
          h = w &&& unquote(@high7)

          cond do
            m != 0 -> unquote(last)(bin, fr, len, w, m)
            h == 0 -> unquote(name(st, :ascii))(rest, fr, len + 7)
            true -> unquote(sample(opts[:dense], two))
          end
        end
      end

      defp unquote(utf8)(bin, fr, len),
        do: unquote(last_bytes(st, at_end, opts[:none], opts[:text]))
    end
  end

  # A word that has a special byte, or the end of the input. m is `special7(w)`.
  defp utf8_last(st, go, opts) do
    at_special = at_first_bit(quote(do: m), opts[:end_at])

    quote do
      defp unquote(name(st, :utf8_last))(<<bin::binary>>, fr, len, w, m) do
        h = w &&& unquote(@high7)

        cond do
          m > h -> unquote(at_special)
          w >= 0xE0000000000000 -> unquote(multi_byte(st, go, line_at: opts[:line_at]))
          true -> unquote(before_special(st, go, at_special))
        end
      end
    end
  end

  # `dense` gets one word of each 512 bytes: a test of each word takes too much time.
  defp sample(nil, body), do: body

  defp sample(dense, body) do
    quote do
      if (len &&& 0x1F8) == 0x100,
        do: unquote(dense)(bin, fr, len, w),
        else: unquote(body)
    end
  end

  # ---- UTF-8

  # The word `w` starts with a character of three or four bytes, or with a bad byte. The code
  # `go.(n, value)` continues after n bytes. With `large: true`, one step also takes the bytes
  # after a character: each change of the character size is a branch that the processor cannot
  # predict.
  defp multi_byte(st, go, opts) do
    bad = quote(do: unquote(name(st, :bad))(fr))
    x = quote(do: x)
    {pair?, three} = three_byte_steps(st, go, opts, x)

    quote do
      if w >= 0xF0000000000000 do
        x = w >>> 24

        if (x &&& 0xF8C0C0C0) == 0xF0808080 and x >= 0xF0908080 and x <= 0xF48FBFBF,
          do: unquote(go.(4, x)),
          else: unquote(bad)
      else
        x = w >>> 8

        if unquote(pair?) do
          unquote(go.(6, x))
        else
          x = w >>> 32
          if unquote(three_bytes?(x)), do: unquote(three), else: unquote(bad)
        end
      end
    end
  end

  # The test for a step of two characters of three bytes, and the step after one such character
  defp three_byte_steps(st, go, opts, x) do
    three = go.(3, x)
    x2 = quote(do: unquote(x) >>> 24)

    cond do
      line_at = opts[:line_at] ->
        {quote do
           unquote(pair?(x)) and not unquote(line?(x)) and not unquote(line?(x2))
         end, quote(do: if(unquote(line?(x)), do: unquote(line_at), else: unquote(three)))}

      opts[:large] ->
        {pair?(x), after_three(st, go, three)}

      true ->
        {pair?(x), three}
    end
  end

  # The four bytes after a character of three bytes: plain bytes, a space and one more character,
  # or characters of one and two bytes. `three` is the code for all other bytes.
  defp after_three(st, go, three) do
    w = quote(do: w)

    quote do
      h = w &&& 0x80808080

      cond do
        h == 0 ->
          if unquote(name(st, :special7))(w) == 0, do: unquote(go.(7, w)), else: unquote(three)

        (w &&& 0xFFF0C0C0) == 0x20E08080 and unquote(second?(w)) ->
          unquote(go.(7, w))

        true ->
          lead = h &&& w <<< 1

          if unquote(two_bytes?()) and unquote(name(st, :special7))(w) == 0 do
            if (lead &&& 0x80) == 0,
              do: unquote(go.(7, w)),
              else: unquote(go.(6, quote(do: w >>> 8)))
          else
            unquote(three)
          end
      end
    end
  end

  # The word `w` starts with characters of one or two bytes, and has no special byte.
  defp two_byte_word(st, go, large?) do
    quote do
      lead = h &&& w <<< 1

      if unquote(two_bytes?()) do
        if (lead &&& 0x80) == 0,
          do: unquote(name(st, :utf8))(rest, fr, len + 7),
          else: unquote(go.(6, nil))
      else
        unquote(first_byte(st, go, large?))
      end
    end
  end

  # The same for a word that can have a special byte. m has the high bit of each special byte, and
  # h keeps only the high bits before the first of them.
  defp before_special(st, go, at_special) do
    quote do
      t = m ||| m >>> 8
      t = t ||| t >>> 16
      t = t ||| t >>> 32
      h = h &&& bxor(t, unquote(@high7))
      lead = h &&& w <<< 1

      if unquote(two_bytes?()) do
        cond do
          m != 0 -> unquote(at_special)
          (lead &&& 0x80) == 0 -> unquote(go.(7, quote(do: w)))
          true -> unquote(go.(6, quote(do: w >>> 8)))
        end
      else
        unquote(first_byte(st, go))
      end
    end
  end

  # The first non-ASCII byte of `w`, which has the first bit of h, is at index i. With `large?`, a
  # character of three bytes after the ASCII bytes or after a character of two bytes is in the
  # same step.
  defp first_byte(st, go, large? \\ false) do
    x = quote(do: x)
    with_three = if large?, do: &with_three(go, &1, &2), else: fn _, code -> code end

    at_first_bit(quote(do: h), fn
      0 ->
        quote do
          x = w >>> 40

          if (x &&& 0xE0C0) == 0xC080 and x >= 0xC280,
            do: unquote(with_three.(2, go.(2, x))),
            else: unquote(name(st, :bad))(fr)
        end

      1 when large? ->
        code = with_three.(1, go.(1, quote(do: w >>> 48)))
        w = quote(do: w)
        quote(do: if(unquote(pair?(w)), do: unquote(go.(7, w)), else: unquote(code)))

      i ->
        code = go.(i, quote(do: w >>> unquote(56 - 8 * i)))
        if i <= 4, do: with_three.(i, code), else: code
    end)
  end

  # A character of three bytes after n bytes is in the same step. `code` is the step without it.
  defp with_three(go, n, code) do
    x = quote(do: x3)

    quote do
      x3 = w >>> unquote(32 - 8 * n)
      if unquote(three_bytes?(x)), do: unquote(go.(n + 3, x)), else: unquote(code)
    end
  end

  # The last three bytes of x are a valid character. E0 needs a second byte from A0, and ED needs
  # a second byte below A0.
  defp three_bytes?(x),
    do: quote(do: (unquote(x) &&& 0xF0C0C0) == 0xE08080 and unquote(second?(x)))

  defp second?(x) do
    quote do
      (unquote(x) &&& 0x0F2000) != 0 and (unquote(x) &&& 0x0F2000) != 0x0D2000
    end
  end

  # The last six bytes of x are two valid characters.
  defp pair?(x) do
    quote do
      (unquote(x) &&& 0xF0C0C0F0C0C0) == 0xE08080E08080 and unquote(second?(x)) and
        unquote(second?(quote(do: unquote(x) >>> 24)))
    end
  end

  # True when x ends with U+2028 or U+2029
  defp line?(x), do: quote(do: (unquote(x) &&& 0xFFFFFE) == 0xE280A8)

  # `lead` has the high bit of each first byte of a character that is not ASCII. True when all
  # characters of the word have one or two bytes and are valid. The last byte can be the first
  # byte of a longer character.
  defp two_bytes? do
    # The high bit of C0 and C1, which are never valid
    short = quote(do: bxor((w &&& 0x1E1E1E1E1E1E1E) + 0x7E7E7E7E7E7E7E, unquote(@high7)))

    quote do
      lead >>> 8 == bxor(h, lead) and (lead >>> 8 &&& (w <<< 2 ||| unquote(short)) >>> 8) == 0
    end
  end
end
