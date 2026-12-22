defmodule ExJSON.ParserEdgeCasesTest do
  use ExUnit.Case, async: true

  alias ExJSON.Parser
  alias ExJSON.TestSupport.ReferenceJSON

  describe "pretty-printed object and array whitespace" do
    test "decodes objects across all indent, colon, and separator whitespace variants" do
      cases = [
        {"{\t\n \"a\":1}", %{"a" => 1}},
        {"{\n        \"a\":1}", %{"a" => 1}},
        {"{\n    \"a\":1}", %{"a" => 1}},
        {"{\n  \"a\":1}", %{"a" => 1}},
        {"{\r\n\t }", %{}},
        {"{\"a\":1 ,\n    \"b\":2}", %{"a" => 1, "b" => 2}},
        {"{\"a\":1 ,\n  \"b\":2}", %{"a" => 1, "b" => 2}},
        {"{\"a\":1 , \n\"b\":2}", %{"a" => 1, "b" => 2}},
        {"{\"a\":1 ,\t \"b\":2}", %{"a" => 1, "b" => 2}},
        {"{\"a\":1 ,\n        \"b\":2}", %{"a" => 1, "b" => 2}},
        {"{\"a\":1 ,\n            \"b\":2}", %{"a" => 1, "b" => 2}},
        {"{\"a\":1 ,\n      \"b\":2}", %{"a" => 1, "b" => 2}},
        {"{\"a\":1 ,\n\t\"b\":2}", %{"a" => 1, "b" => 2}},
        {"{\"a\":1,\n        \"b\":2}", %{"a" => 1, "b" => 2}},
        {"{\"a\":1,\n    \"b\":2}", %{"a" => 1, "b" => 2}},
        {"{\"a\":1,\n  \"b\":2}", %{"a" => 1, "b" => 2}},
        {"{\"a\":1, \n\"b\":2}", %{"a" => 1, "b" => 2}},
        {"{\"a\":1\n  }", %{"a" => 1}},
        {"{\"a\" : \"x\"}", %{"a" => "x"}},
        {"{\"a\" : 1}", %{"a" => 1}},
        {"{\"a\" :1}", %{"a" => 1}},
        {"{\"a\"\t:\r\n\"x\"}", %{"a" => "x"}},
        {"{\"a\":\t\n1}", %{"a" => 1}},
        {"{\"a\":   \"x\"}", %{"a" => "x"}},
        {"{\"a\":1        }", %{"a" => 1}},
        {"{\"a\":1    }", %{"a" => 1}},
        {"{\"a\":1  }", %{"a" => 1}}
      ]

      for {json, expected} <- cases do
        assert {:ok, ^expected} = ExJSON.decode(json)
        assert ExJSON.decode!(json) == ReferenceJSON.decode!(json)
      end
    end

    test "decodes arrays across all indent and separator whitespace variants" do
      cases = [
        {"[\n  ]", []},
        {"[\n    ]", []},
        {"[\n        ]", []},
        {"[\n    1,\n    2,\n        3,\n  4]", [1, 2, 3, 4]},
        {"[1,    2,  3    ]", [1, 2, 3]},
        {"[\t\r\n 1\t,\r\n  2\n        ]", [1, 2]},
        {"[\"a\",    \"b\",        \"c\"]", ["a", "b", "c"]}
      ]

      for {json, expected} <- cases do
        assert {:ok, ^expected} = ExJSON.decode(json)
        assert ExJSON.decode!(json) == ReferenceJSON.decode!(json)
      end
    end

    test "rejects EOF and invalid tokens across object and array whitespace paths" do
      eof_cases = [
        "{\n  ",
        "{\"a\":1 ,\n  ",
        "{\"a\":1,",
        "{\"a\"",
        "{\"a\":",
        "{\"a\":1",
        "{\"abc",
        "{\"a\":\"x\\/y",
        "[\n  ",
        "[1,",
        "[1",
        "[\"abc"
      ]

      for json <- eof_cases do
        assert {:error, :unexpected_end_of_buffer} = ExJSON.decode(json)
      end

      bad_token_cases = [
        {"{\n  1}", "1}"},
        {"{\"a\":1 ,\n  1}", "1}"},
        {"{\"a\":1,2}", "2}"},
        {"{\"a\" 1}", "1}"},
        {"{\"a\":}", "}"},
        {"{\"a\":1 2}", "2}"},
        {"[1,]", "]"},
        {"[1 2]", "2]"},
        {<<"{\"a\":\"x\\/y", 0x01, "\"}">>, <<0x01, "\"}">>}
      ]

      for {json, expected_tok} <- bad_token_cases do
        assert {:error, {:unexpected_token, ^expected_tok}} = ExJSON.decode(json)
      end
    end
  end

  describe "Clinger exact-to-fallback floats and numeric boundaries" do
    test "matches stdlib JSON around 2^53 mantissa limit in top-level, objects, and arrays" do
      literals = [
        "900719925474099.0",
        "900719925474099.1",
        "900719925474099.2",
        "900719925474099.3",
        "900719925474099.5",
        "900719925474099.9",
        "9007199254740992.5",
        "0.9007199254740992",
        "0.9007199254740995",
        "0.1234567890123456789012345",
        "1.00000000000000000000001",
        "1.5e2",
        "1.5E-2",
        "0.25e+3",
        "900719925474099.5e-3",
        "0e0",
        "0E+5",
        "-0e0",
        "-0.5",
        "99999999999999999",
        "999999999999999999",
        "9999999999999999999",
        "12345678901234567890.25",
        "12345678901234567890e2",
        "-999999999999999999",
        "-9999999999999999999",
        "-12345678901234567890.25",
        "-12345678901234567890E-2"
      ]

      for lit <- literals do
        expected = ReferenceJSON.decode!(lit)
        assert ExJSON.decode!(lit) == expected
        assert ExJSON.decode!("{\"v\":#{lit}}") == %{"v" => expected}
        assert ExJSON.decode!("[#{lit}]") == [expected]
      end
    end

    test "rejects malformed and overflowing exponents in top-level, objects, and arrays" do
      eof_exps = ["1.5e", "1.5e+", "1.5e-", "1e", "1e+", "1e-", "0e", "0e+", "-0e", "-0e-"]

      for lit <- eof_exps do
        assert {:error, :unexpected_end_of_buffer} = ExJSON.decode(lit)
        assert {:error, {:unexpected_token, _}} = ExJSON.decode("{\"v\":#{lit}}")
        assert {:error, {:unexpected_token, _}} = ExJSON.decode("[#{lit}]")
      end

      bad_exps = ["1.5ex", "1ex", "0ex", "-0ex", "1e9999", "1.5e9999", "-1e9999"]

      for lit <- bad_exps do
        assert {:error, {:unexpected_token, _}} = ExJSON.decode(lit)
        assert {:error, {:unexpected_token, _}} = ExJSON.decode("{\"v\":#{lit}}")
        assert {:error, {:unexpected_token, _}} = ExJSON.decode("[#{lit}]")
      end
    end
  end

  describe "numbers at the root, in arrays, in objects, and with decode/2 options" do
    @digits "31415926535897932384626433832795028841971693993751"
    @around_invalid_number [{"", "?"}, {"[", "]"}, {"{\"v\":", "}"}]

    test "converts each count of digits before and after the point" do
      for sign <- ["", "-"], int_len <- 1..40 do
        assert_number(sign <> binary_part(@digits, 0, int_len))
      end

      ints = ["0", "7", "1234567", "57646075229", "57646075230", "57646075230342347"]

      for sign <- ["", "-"],
          int <- ints ++ ["576460752303423487", "576460752303423488", "9999999999999999999"],
          frac_len <- 1..40 do
        assert_number("#{sign}#{int}.#{binary_part(@digits, 0, frac_len)}")
      end

      for zeros <- 1..30, digits <- ["7", "123456789", "31415926535897932"] do
        assert_number("-0.#{String.duplicate("0", zeros)}#{digits}")
      end
    end

    test "rounds long decimals to the nearest float" do
      # The last four need the remainder of the division to round correctly.
      for sign <- ["", "-"],
          text <- [
            "65.613616999999977",
            "0.30000000000000004",
            "9.007199254740993",
            "576460752303423.487",
            "0.576460752303423487",
            "0.012802428739765369",
            "0.16094419221752089",
            "2.6176725528804623",
            "24.130027486334372"
          ] do
        assert_number(sign <> text)
      end

      Enum.reduce(1..2_000, :rand.seed_s(:exsss, {2, 53, 59}), fn i, rng ->
        {mantissa, rng} = :rand.uniform_s(576_460_752_303_423_487, rng)
        digits = String.pad_leading(Integer.to_string(mantissa), 19, "0")
        {int, frac} = String.split_at(digits, rem(i, 18) + 1)
        assert_number("#{String.to_integer(int)}.#{frac}")
        rng
      end)
    end

    test "applies each form of exponent" do
      mantissas = [
        "0",
        "7",
        "7.5",
        "0.25",
        "1234.5678901",
        "9007199254740992",
        "9007199254740993",
        "0.30000000000000004",
        "1234567890123456789",
        "123456789012345678901234567890123456789",
        "1234567890123456789.5",
        "0.31415926535897932384626433"
      ]

      exponents = ["0", "00", "5", "21", "22", "23", "24", "0000000000000000000022", "100", "250"]

      for sign <- ["", "-"],
          mantissa <- mantissas,
          e <- ["e", "E", "e+", "E+", "e-", "E-"],
          exponent <- exponents do
        assert_number(sign <> mantissa <> e <> exponent)
      end

      for text <- ["0e400", "-0.0e400", "7.5e-400", "-7e-99999999999999999999"],
          do: assert_number(text)
    end

    test "reports the token and the position of an invalid number" do
      # The valid start of the text, and the rest, which is the token of the error.
      invalid = [
        {"", "-"},
        {"", "-x"},
        {"-0", "1"},
        {"0", "1"},
        {"0", "."},
        {"1", "."},
        {"-1", ".x"},
        {"1.5", ".3"},
        {"1.5", ":1234567"},
        {"1.5", "/1234567"},
        {"1.5", <<0xB5, "1234567">>},
        {"-1.5", "x"},
        {"1.234567", "x"},
        {"1.2345678", "x"},
        {"0e", ""},
        {"-0e", "+"},
        {"1e", "-"},
        {"-1E", "x"},
        {"1.5e", ""},
        {"1.5e", "+x"},
        {"1e5", "e5"},
        {"-7.5e+22", "x"},
        {"0.25E-23", "x"},
        {"-12345678901234567890", "."},
        {"12345678901234567890e", ""},
        {"12345678901234567890.5e", "-"},
        {"0.31415926535897932384626433e", ""}
      ]

      for {start, rest} <- invalid, {open, close} <- @around_invalid_number do
        json = open <> start <> rest <> close
        assert_number_error(json, rest <> close, byte_size(open <> start))
      end

      for text <- ["1e400", "-1.5e400", "1.5e00000000000000000400", "12345678901234567890e300"],
          {open, close} <- @around_invalid_number do
        assert_number_error(open <> text <> close, text, byte_size(open))
      end
    end

    # Arrays, objects, and decode/2 with options have their own number functions. The decoder
    # reads seven bytes at a time after the point, so the bytes after the number are different.
    # The strings and keys after the number are correct only if the position is correct.
    defp assert_number(text) do
      number = reference_number(text)

      for {json, expected} <- [
            {text, number},
            {"#{text}\n       ", number},
            {"[#{text}]", [number]},
            {"[#{text},\"next\"]", [number, "next"]},
            {"[#{text}        ,1234567]", [number, 1_234_567]},
            {"{\"v\":#{text}}", %{"v" => number}},
            {"{\"v\":#{text},\"next\":1234567}", %{"v" => number, "next" => 1_234_567}},
            {"{\"v\":#{text}\n}", %{"v" => number}}
          ],
          opts <- [[], [keys: :copy]] do
        assert {json, opts, float_bits(ExJSON.decode!(json, opts))} ==
                 {json, opts, float_bits(expected)}
      end
    end

    defp reference_number(text) do
      if String.contains?(text, [".", "e", "E"]),
        do: text |> String.replace(~r/^(-?\d+)([eE])/, "\\1.0\\2") |> :erlang.binary_to_float(),
        else: String.to_integer(text)
    end

    # The bits of 0.0 and -0.0 are different.
    defp float_bits(list) when is_list(list), do: Enum.map(list, &float_bits/1)
    defp float_bits(map) when is_map(map), do: Map.new(map, fn {k, v} -> {k, float_bits(v)} end)
    defp float_bits(float) when is_float(float), do: <<float::float>>
    defp float_bits(other), do: other

    defp assert_number_error(json, token, position) do
      for opts <- [[], [keys: :copy]] do
        assert ExJSON.decode(json, opts) == {:error, {:unexpected_token, token}}
        assert %{position: ^position} = catch_error(ExJSON.decode!(json, opts))
      end
    end
  end

  describe "direct parser module entry points" do
    test "handles non-binary bitstrings and trailing tokens in ExJSON.Parser" do
      assert {:error, {:unexpected_token, <<1::1>>}} = Parser.parse(<<1::1>>)
      assert {:error, {:unexpected_token, <<5::3>>}} = Parser.decode(<<5::3>>)
      assert Parser.decode!("  42  ") == 42

      err =
        assert_raise ExJSON.Decoder.UnexpectedTokenError,
                     "Invalid JSON - unexpected token at position 2 >>trailing<<",
                     fn -> Parser.decode!("1 trailing") end

      assert err.position == 2

      eof_err =
        assert_raise ExJSON.Decoder.UnexpectedEndOfBufferError,
                     "Invalid JSON - unexpected end of buffer at position 3",
                     fn -> Parser.decode!("[1,") end

      assert eof_err.position == 3
    end

    test "covers ExJSON.Parser.Number.parse/1 edge cases" do
      assert {:ok, 0, ""} = Parser.Number.parse("-0")
      assert {:ok, -0.5, ""} = Parser.Number.parse("-0.5")
      assert {:ok, -0.0, ""} = Parser.Number.parse("-0e1")
      assert {:ok, -0.0, "x"} = Parser.Number.parse("-0E-2x")
      assert {:ok, 0, ""} = Parser.Number.parse("0")
      assert {:ok, 0.5, ""} = Parser.Number.parse("0.5")
      assert {:ok, +0.0, ""} = Parser.Number.parse("0e1")
      assert {:ok, +0.0, "y"} = Parser.Number.parse("0E+2y")
      assert {:ok, 123, "abc"} = Parser.Number.parse("123abc")

      assert {:error, :unexpected_end_of_buffer} = Parser.Number.parse("-")
      assert {:error, {:unexpected_token, "x"}} = Parser.Number.parse("-x")
      assert {:error, :unexpected_end_of_buffer} = Parser.Number.parse("1.5e")
      assert {:error, :unexpected_end_of_buffer} = Parser.Number.parse("1.5e+")
      assert {:error, :unexpected_end_of_buffer} = Parser.Number.parse("1.5e-")
      assert {:error, {:unexpected_token, "x"}} = Parser.Number.parse("1.5ex")
      assert {:error, {:unexpected_token, "1e9999"}} = Parser.Number.parse("1e9999")
    end

    test "covers ExJSON.Parser.Unicode.parse/1 hex, surrogate, and error paths" do
      assert {:ok, "ß", ""} = Parser.Unicode.parse("\\u00df")
      assert {:ok, "ß", "tail"} = Parser.Unicode.parse("\\u00DFtail")
      assert {:ok, "😍", "tail"} = Parser.Unicode.parse("\\uD83D\\uDE0Dtail")
      assert {:ok, "😍", ""} = Parser.Unicode.parse("\\ud83d\\ude0d")

      assert {:error, :unexpected_end_of_buffer} = Parser.Unicode.parse("")
      assert {:error, {:unexpected_token, "abc"}} = Parser.Unicode.parse("abc")
      assert {:error, {:unexpected_token, "g"}} = Parser.Unicode.parse("\\u123g")
      assert {:error, {:unexpected_token, "g"}} = Parser.Unicode.parse("\\u12g")
      assert {:error, :unexpected_end_of_buffer} = Parser.Unicode.parse("\\u12")
      assert {:error, :unexpected_end_of_buffer} = Parser.Unicode.parse("\\u")
      assert {:error, {:unexpected_token, "DC00"}} = Parser.Unicode.parse("\\uDC00")
      assert {:error, :unexpected_end_of_buffer} = Parser.Unicode.parse("\\uD83D")
      assert {:error, :unexpected_end_of_buffer} = Parser.Unicode.parse("\\uD83D\\")
      assert {:error, {:unexpected_token, "x"}} = Parser.Unicode.parse("\\uD83Dx")
      assert {:error, {:unexpected_token, "\\u0041"}} = Parser.Unicode.parse("\\uD83D\\u0041")
      assert {:error, {:unexpected_token, "g"}} = Parser.Unicode.parse("\\uD83D\\u12g")
    end

    test "covers sub-parser entry errors on Array, Object, and String modules" do
      for mod <- [Parser.Array, Parser.Object, Parser.String] do
        assert {:error, :unexpected_end_of_buffer} = mod.parse("")
        assert {:error, {:unexpected_token, "bad"}} = mod.parse("bad")
      end
    end
  end

  describe "string scanner UTF-8, escape, and segment edge cases" do
    test "handles batched \\uXXXX prefix fallbacks and segment flushes" do
      cases = [
        {~S("p\u0041\u0042\u0043\u0044\u0045\u0046\uD83D\uDE0D"), "pABCDEF😍"},
        {~S("p\u0041\u0042\uD83D\uDE0D\u0045\u0046\u0047\u0048"), "pAB😍EFGH"},
        {~S("p\u0041\u0042\u0043\u0044\u0045\u0046\u0047\u0048"), "pABCDEFGH"},
        {~S("\u0041"), "A"},
        {~S("a\nb\nc\nd\ne\nf\ng\nh\n"), "a\nb\nc\nd\ne\nf\ng\nh\n"},
        {~S("a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\nm\nn\no\np\n"),
         "a\nb\nc\nd\ne\nf\ng\nh\ni\nj\nk\nl\nm\nn\no\np\n"}
      ]

      for {json, expected} <- cases do
        assert {:ok, ^expected} = ExJSON.decode(json)
        assert ExJSON.decode!(json) == ReferenceJSON.decode!(json)
      end

      assert {:error, {:unexpected_token, _}} =
               ExJSON.decode(~S("p\u0041\u0042\u0043\u0044\u0045\u0046\u0047\u123g"))
    end

    test "handles multi-escape object values and UTF-8 handoff inside objects" do
      for n <- 1..6 do
        raw = Enum.map_join(1..n, fn i -> "seg#{i}\\n" end)
        expected = Enum.map_join(1..n, fn i -> "seg#{i}\n" end)
        expected_tail = expected <> "tail"

        assert {:ok, %{"k" => ^expected}} = ExJSON.decode(~s({"k":"#{raw}"}))
        assert {:ok, %{"k" => ^expected_tail}} = ExJSON.decode(~s({"k":"#{raw}tail"}))
      end

      json = ~S({"k":"a\nb\nc\nüber\t🌍"})
      assert {:ok, %{"k" => "a\nb\nc\nüber\t🌍"}} = ExJSON.decode(json)

      long_utf8 = String.duplicate("é", 40)
      assert {:ok, ^long_utf8} = ExJSON.decode("\"#{long_utf8}\"")
      assert {:ok, %{"k" => ^long_utf8}} = ExJSON.decode(~s({"k":"#{long_utf8}"}))
    end

    test "rejects EOF, control chars, and invalid UTF-8 in plain and escaped strings" do
      assert {:error, :unexpected_end_of_buffer} = ExJSON.decode("\"éabc")
      assert {:error, :unexpected_end_of_buffer} = ExJSON.decode("\"a\\nbcd")
      assert {:error, :unexpected_end_of_buffer} = ExJSON.decode("\"a\\nébc")

      assert {:error, {:unexpected_token, _}} = ExJSON.decode(<<"\"é", 0x01, "\"">>)
      assert {:error, {:unexpected_token, _}} = ExJSON.decode(<<"\"a\\nb", 0x05, "\"">>)
      assert {:error, {:unexpected_token, _}} = ExJSON.decode(<<"\"a\\né", 0x01, "\"">>)

      for ctrl <- 0x00..0x1F do
        assert {:error, {:unexpected_token, _}} = ExJSON.decode(<<"\"", ctrl, "\"">>)
        assert {:error, {:unexpected_token, _}} = ExJSON.decode(<<"{\"", ctrl, "\":1}">>)
        assert {:error, {:unexpected_token, _}} = ExJSON.decode(<<"{\"k\":\"", ctrl, "\"}">>)
        assert {:error, {:unexpected_token, _}} = ExJSON.decode(<<"[\"", ctrl, "\"]">>)
      end

      bad_utf8_sequences = [
        <<0x80>>,
        <<0xBF>>,
        <<0xC0, 0xAF>>,
        <<0xC3>>,
        <<0xE0, 0x80, 0xAF>>,
        <<0xE2, 0x82>>,
        <<0xED, 0xA0, 0x80>>,
        <<0xED, 0xBF, 0xBF>>,
        <<0xF0, 0x9F, 0x98>>,
        <<0xF4, 0x90, 0x80, 0x80>>,
        <<0xFF>>
      ]

      for bad <- bad_utf8_sequences do
        assert {:error, {:unexpected_token, _}} = ExJSON.decode(<<"\"", bad::binary, "\"">>)
        assert {:error, {:unexpected_token, _}} = ExJSON.decode(<<"\"a\\n", bad::binary, "\"">>)
        assert {:error, {:unexpected_token, _}} = ExJSON.decode(<<"{\"", bad::binary, "\":1}">>)

        assert {:error, {:unexpected_token, _}} =
                 ExJSON.decode(<<"{\"k\":\"", bad::binary, "\"}">>)

        assert {:error, {:unexpected_token, _}} = ExJSON.decode(<<"[\"", bad::binary, "\"]">>)
      end
    end

    # Each part of a string: its text in the document, and its text in the value.
    @string_parts [
      {"a", "a"},
      {"\\n", "\n"},
      {"\\\"", "\""},
      {"\\u0041", "A"},
      {"\\u00e9", "é"},
      {"\\u007f\\u0080", "\u007F\u0080"},
      {"\\u4f60", "你"},
      {"\\u07ff\\u0800", "\u07FF\u0800"},
      {"\\ud83d\\ude00", "😀"},
      {"é", "é"},
      {"你", "你"},
      {"😀", "😀"}
    ]

    test "decodes each escape and each character at each place of short and long strings" do
      for {raw, value} <- @string_parts, before <- 0..130, rest <- [0, 3, 60, 130] do
        {left, right} = {plain(before), plain(rest)}
        assert_string(left <> raw <> right, left <> value <> right)
      end

      for {raw1, value1} <- @string_parts,
          {raw2, value2} <- @string_parts,
          {raw3, value3} <- @string_parts,
          start <- [0, 5, 45] do
        assert_string(
          plain(start) <> raw1 <> raw2 <> raw3,
          plain(start) <> value1 <> value2 <> value3
        )
      end
    end

    test "decodes many parts with gaps of each size between them" do
      # The decoder changes its method after 40 and 56 bytes, 8 escapes, and 112 bytes.
      for gap <- [0, 1, 6, 7, 8, 13, 27, 39, 40, 41, 55, 56, 57, 111, 112, 113],
          count <- 1..18,
          {raw, value} <- @string_parts do
        assert_string(
          String.duplicate(plain(gap) <> raw, count) <> "end",
          String.duplicate(plain(gap) <> value, count) <> "end"
        )
      end

      for long <- [41, 57], short <- [0, 2, 20], {raw, value} <- @string_parts do
        assert_string(
          String.duplicate(plain(long) <> raw <> plain(short) <> raw, 9),
          String.duplicate(plain(long) <> value <> plain(short) <> value, 9)
        )
      end
    end

    test "decodes text that mixes characters of one to four bytes" do
      chars = ["a", " ", "é", "ế", "한", "\u2028", "😀"]

      for a <- chars, b <- chars, c <- chars, d <- chars, start <- [0, 3, 45] do
        text = plain(start) <> String.duplicate(a <> b <> c <> d, 5)
        assert_string(text, text)
      end
    end

    test "reports the position of a bad byte or a bad escape at each place of a string" do
      # The bad text, and the index of the byte that the error names.
      bad_parts = [
        {<<0x1F>>, 0},
        {<<0x80>>, 0},
        {<<0xC1, 0xBF>>, 0},
        {<<0xC3>>, 0},
        {<<0xE0, 0x9F, 0xBF>>, 0},
        {<<0xE2, 0x80>>, 0},
        {<<0xED, 0xA0, 0x80>>, 0},
        {<<0xF0, 0x8F, 0xBF, 0xBF>>, 0},
        {<<0xF4, 0x90, 0x80, 0x80>>, 0},
        {"\\q", 0},
        {"\\u12g4", 4},
        {"\\ud83dx", 6},
        {"\\ud83d\\u0041", 6},
        {"\\ud83d\\ud83d", 6},
        {"\\ude00", 2}
      ]

      for {bad, index} <- bad_parts,
          {raw, _value} <- [{"", ""} | @string_parts],
          gap <- [0, 1, 5, 6, 7, 20, 45, 60, 113],
          rest <- ["", "abc", "éabcdefg", "你好abcd"],
          {open, close} <- [{"\"", "\""}, {"[\"", "\"]"}, {"{\"k\":\"", "\"}"}, {"{\"", "\":1}"}] do
        start = open <> raw <> plain(gap)
        json = start <> bad <> rest <> close
        position = byte_size(start) + index
        token = binary_part(json, position, byte_size(json) - position)

        for opts <- [[], [keys: :copy]] do
          assert ExJSON.decode(json, opts) == {:error, {:unexpected_token, token}}
          assert %{position: ^position} = catch_error(ExJSON.decode!(json, opts))
        end
      end
    end

    test "finds an error after many escapes in a time that grows with the size" do
      # If the time grows with the square of the size, this test does not end in its time limit.
      raw = String.duplicate("\\u00e9\\ud83d\\ude00", 300_000)

      assert ExJSON.decode("[\"" <> raw <> "\\q\"]") == {:error, {:unexpected_token, "\\q\"]"}}
      assert ExJSON.decode("[\"" <> raw) == {:error, :unexpected_end_of_buffer}
    end

    test "reports the end of the document inside of a string" do
      for gap <- [0, 5, 45, 60], open <- ["\"", "[\"", "{\"k\":\"", "{\""] do
        raw = Enum.map_join(@string_parts, fn {raw, _value} -> raw <> plain(gap) end)

        for size <- 0..byte_size(raw) do
          json = open <> binary_part(raw, 0, size)
          assert ExJSON.decode(json) == {:error, :unexpected_end_of_buffer}
          assert ExJSON.decode(json, keys: :copy) == {:error, :unexpected_end_of_buffer}
        end
      end
    end

    # `size` bytes of plain text
    defp plain(size), do: binary_part(String.duplicate("The quick brown fox. ", 7), 0, size)

    # Each form of string has its own functions: at the root, in arrays, as value, and as key.
    defp assert_string(raw, value) do
      for {json, expected} <- [
            {"\"#{raw}\"", value},
            {"[\"#{raw}\"]", [value]},
            {"[\"#{raw}\" , \"#{raw}\",1]", [value, value, 1]},
            {"{\"k\":\"#{raw}\"}", %{"k" => value}},
            {"{\"#{raw}\":\"#{raw}\",\"next\":1}", %{value => value, "next" => 1}}
          ],
          opts <- [[], [keys: :copy]] do
        assert {json, opts, ExJSON.decode!(json, opts)} == {json, opts, expected}
      end
    end
  end

  describe "duplicate keys, Unicode scalar boundaries, and deep alternating nesting" do
    test "uses last-key-wins for plain and escaped duplicate object keys" do
      assert {:ok, %{"a" => 2}} = ExJSON.decode(~S({"a":1,"a":2}))
      assert {:ok, %{"a" => 2}} = ExJSON.decode(~S({"a":1,"\u0061":2}))

      assert {:ok, %{"a" => 3, "b" => 2, "c" => 4, "d" => 5}} =
               ExJSON.decode(~S({"a":1,"b":2,"c":4,"a":3,"d":5}))
    end

    test "round-trips Unicode scalar boundaries including NUL, surrogate edges, and U+10FFFF" do
      cases = [
        {~S("\u0000"), <<0>>},
        {~S("\uD7FF"), <<0xD7FF::utf8>>},
        {~S("\uE000"), <<0xE000::utf8>>},
        {~S("\uFFFE\uFFFF"), <<0xFFFE::utf8, 0xFFFF::utf8>>},
        {~S("\uD800\uDC00"), <<0x10000::utf8>>},
        {~S("\uDBFF\uDFFF"), <<0x10FFFF::utf8>>}
      ]

      for {json, expected} <- cases do
        assert {:ok, ^expected} = ExJSON.decode(json)
        assert ExJSON.decode!(json) == ReferenceJSON.decode!(json)
        assert {:ok, %{"k" => ^expected}} = ExJSON.decode("{\"k\":#{json}}")
        assert {:ok, %{^expected => 1}} = ExJSON.decode("{#{json}:1}")
        assert {:ok, [^expected]} = ExJSON.decode("[#{json}]")
        assert ExJSON.decode!(ExJSON.encode!(expected)) == expected
      end
    end

    test "round-trips 500 levels of alternating nested objects and arrays" do
      nested =
        Enum.reduce(1..500, "leaf", fn idx, acc ->
          if rem(idx, 2) == 0, do: %{"n" => acc}, else: [acc]
        end)

      encoded = ExJSON.encode!(nested)
      assert ExJSON.decode!(encoded) == nested
      assert ReferenceJSON.decode!(encoded) == nested
    end
  end
end
