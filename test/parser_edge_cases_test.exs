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
