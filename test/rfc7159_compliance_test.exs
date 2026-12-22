Code.require_file("test_helper.exs", __DIR__)

defmodule RFC7159ComplianceTest do
  use ExUnit.Case, async: true

  alias ExJSON.Decoder.UnexpectedTokenError
  alias ExJSON.Encoder.Error, as: EncoderError
  alias ExJSON.Parser
  alias ExJSON.Parser.Unicode, as: UnicodeParser

  describe "JSONTestSuite y_* (must accept)" do
    test "accepts valid arrays, structures, and RFC 7159 whitespace" do
      cases = [
        {"[]", []},
        {"[ ]", []},
        {"[\t\r\n ]", []},
        {"[[]   ]", [[]]},
        {"[false,null,true,0,1,-1,\"\",[],{}]", [false, nil, true, 0, 1, -1, "", [], %{}]},
        {"[1,2,3]", [1, 2, 3]},
        {"[ 1 , 2 , 3 ]", [1, 2, 3]},
        {"\t\r\n true \r\n\t", true},
        {" false ", false},
        {" null ", nil},
        {"42", 42},
        {"\"hello\"", "hello"},
        {"{}", %{}},
        {"{ }", %{}},
        {"{\n  \"a\": 1,\n  \"b\": [\n    \"x\",\n    \"y\"\n  ]\n}",
         %{"a" => 1, "b" => ["x", "y"]}}
      ]

      for {input, expected} <- cases do
        assert {:ok, ^expected} = ExJSON.decode(input), "failed on #{inspect(input)}"
        assert ExJSON.decode!(input) == expected
      end

      deep = String.duplicate("[", 500) <> String.duplicate("]", 500)
      assert {:ok, nested} = ExJSON.decode(deep)
      assert is_list(nested)
    end

    test "accepts valid RFC 7159 numbers and IEEE 754 binary64 boundary values" do
      exact_cases = [
        {"0", 0},
        {"-0", 0},
        {"1", 1},
        {"-1", -1},
        {"1234567890", 1_234_567_890},
        {"-1234567890", -1_234_567_890},
        {"999999999999999999", 999_999_999_999_999_999},
        {"1000000000000000000", 1_000_000_000_000_000_000},
        {"-999999999999999999", -999_999_999_999_999_999},
        {"-1000000000000000000", -1_000_000_000_000_000_000},
        {"123456789012345678901234567890", 123_456_789_012_345_678_901_234_567_890},
        {"-123456789012345678901234567890", -123_456_789_012_345_678_901_234_567_890},
        {"0.0", 0.0},
        {"0e1", 0.0},
        {"0e+1", 0.0},
        {"0e-1", 0.0},
        {"0E0", 0.0},
        {"0e9999", 0.0},
        {"0.0e9999", 0.0},
        {"1e01", 10.0},
        {"1e+00", 1.0},
        {"1e-00", 1.0},
        {"1e+000000000000000000001", 10.0},
        {"1E22", 1.0e22},
        {"123e65", 1.23e67},
        {"123e-65", 1.23e-63},
        {"123.456e-789", 0.0},
        {"0." <> String.duplicate("0", 500) <> "1e500", 0.1},
        {"1" <> String.duplicate("0", 500) <> "e-500", 1.0}
      ]

      for {raw, expected} <- exact_cases do
        assert {:ok, ^expected} = ExJSON.decode(raw), "top-level failed for #{raw}"

        assert {:ok, %{"v" => ^expected}} = ExJSON.decode(~s({"v":#{raw}})),
               "obj failed for #{raw}"

        assert {:ok, [^expected]} = ExJSON.decode("[#{raw}]"), "arr failed for #{raw}"
      end

      bit_exact_floats = [
        {"-0.0", -0.0},
        {"-0e0", -0.0},
        {"-0e9999", -0.0},
        {"-1e-1000", -0.0},
        {"1e-1000", 0.0},
        {"5e-324", 5.0e-324},
        {"4.9e-324", 5.0e-324},
        {"2.4e-324", 0.0},
        {"-2.4e-324", -0.0},
        {"2.225073858507201e-308", 2.225073858507201e-308},
        {"2.2250738585072014e-308", 2.2250738585072014e-308},
        {"1.7976931348623157e308", 1.7_976_931_348_623_157e308},
        {"-1.7976931348623157e308", -1.7_976_931_348_623_157e308},
        {"17976931348623157" <> String.duplicate("0", 292) <> ".0", 1.7_976_931_348_623_157e308},
        {"900719925474099.2", 900_719_925_474_099.2},
        {"900719925474099.25", 900_719_925_474_099.2},
        {"9007199254740992.0", 9_007_199_254_740_992.0},
        {"9007199254740993.0", 9_007_199_254_740_992.0},
        {"9007199254740993.5", 9_007_199_254_740_994.0},
        {"900719925474100.0", 900_719_925_474_100.0},
        {"999999999999999999.5", 1.0e18},
        {"0.0000000000000000000001", 1.0e-22},
        {"0.00000000000000000000001", 1.0e-23}
      ]

      for {raw, expected} <- bit_exact_floats do
        {:ok, top} = ExJSON.decode(raw)
        {:ok, %{"v" => obj_v}} = ExJSON.decode(~s({"v":#{raw}}))
        {:ok, [arr_v]} = ExJSON.decode("[#{raw}]")
        assert <<top::float>> === <<expected::float>>, "top bit mismatch for #{raw}"
        assert <<obj_v::float>> === <<expected::float>>, "obj bit mismatch for #{raw}"
        assert <<arr_v::float>> === <<expected::float>>, "arr bit mismatch for #{raw}"
      end
    end

    test "accepts valid objects including empty keys, null-byte keys, and duplicate keys" do
      assert ExJSON.decode(~S({"":0})) == {:ok, %{"" => 0}}
      assert ExJSON.decode(~S({"\u0000":1})) == {:ok, %{<<0>> => 1}}
      assert ExJSON.decode(~S({"a":"b","a":"c"})) == {:ok, %{"a" => "c"}}

      assert ExJSON.decode(~S({"a":1,"b":2,"c":3,"d":4,"e":5,"b":9})) ==
               {:ok, %{"a" => 1, "b" => 9, "c" => 3, "d" => 4, "e" => 5}}

      assert ExJSON.decode(~S({"foo\u0000bar":42})) == {:ok, %{"foo\0bar" => 42}}
    end

    test "accepts valid strings, escapes, surrogate pairs, noncharacters, and raw UTF-8" do
      cases = [
        {~S(""), ""},
        {~S("\"\\\/\b\f\n\r\t"), "\"\\/\b\f\n\r\t"},
        {~S("\u0000"), <<0>>},
        {~S("\u001f"), <<0x1F>>},
        {~S("\u0020"), " "},
        {~S("\u0061"), "a"},
        {~S("\u007f"), <<0x7F>>},
        {~S("\u00A0"), <<0xC2, 0xA0>>},
        {~S("\u2028\u2029"), "\u2028\u2029"},
        {~S("\uFFFD"), "\uFFFD"},
        {~S("\uFFFF"), <<0xEF, 0xBF, 0xBF>>},
        {~S("\uD800\uDC00"), <<0x10000::utf8>>},
        {~S("\uDBFF\uDFFF"), <<0x10FFFF::utf8>>},
        {~S("\ud83d\ude00\uD83D\uDE0D"), "😀😍"},
        {~S("\u0060\u012a\u12AB"), "`\u012A\u12AB"},
        {~S("\u0041\u0042"), "AB"},
        {~S("\u0041\u0042\u0043\u0044"), "ABCD"},
        {~S("\u0041\u0042\u0043\u0044\u0045"), "ABCDE"},
        {~S("prefix\u0041\u0042\u0043\u0044\u0045suffix"), "prefixABCDEsuffix"},
        {~S("p\u0041\u0042"), "pAB"},
        {~S("p\u0041\u0042\u0043\u0044"), "pABCD"},
        {~S("p\u0041\uD83D\uDE0D"), "pA😍"},
        {~S("p\u0041\u0042\uD83D\uDE0D"), "pAB😍"},
        {"\"" <> String.duplicate("a", 20) <> "πΩ中文🚀" <> String.duplicate("b", 20) <> "\"",
         String.duplicate("a", 20) <> "πΩ中文🚀" <> String.duplicate("b", 20)},
        {"\"" <> String.duplicate("a", 10) <> "\\n" <> "πΩ" <> "\\t" <> "🚀\"",
         String.duplicate("a", 10) <> "\nπΩ\t🚀"},
        {~S("\u0041\uD83D\uDE0D\u0042\u0043\uD83D\uDE00"), "A😍BC😀"},
        {~S("\u0041\u0042\u0043\uD83D\uDE0D"), "ABC😍"},
        {"\"" <> String.duplicate("a", 30) <> "\\n" <> String.duplicate("π", 20) <> "\\t\"",
         String.duplicate("a", 30) <> "\n" <> String.duplicate("π", 20) <> "\t"},
        {<<?", 0x7F, ?">>, <<0x7F>>},
        {<<?", 0xEF, 0xBB, 0xBF, ?">>, "\uFEFF"},
        {"\"\u2028\u2029\"", "\u2028\u2029"},
        {"\"πΩ中文🚀\"", "πΩ中文🚀"}
      ]

      for {raw, expected} <- cases do
        assert {:ok, ^expected} = ExJSON.decode(raw), "failed on #{inspect(raw)}"
        assert {:ok, %{"k" => ^expected}} = ExJSON.decode("{\"k\":#{raw}}")
        assert {:ok, [^expected]} = ExJSON.decode("[#{raw}]")
      end
    end
  end

  describe "JSONTestSuite n_* (must reject)" do
    test "rejects malformed arrays" do
      invalid_arrays = [
        "[",
        "]",
        "[1",
        "[1,",
        "[,]",
        "[,1]",
        "[1,]",
        "[1,,2]",
        "[1 2]",
        "[1:2]",
        "[1,2]]",
        "[[1,2]",
        "[*]",
        "[\"x\",]",
        "[1, true,]",
        "[1,2,3,]",
        "[\"\",]",
        "[1, 2, 3 4]",
        "[] []",
        "[1]x"
      ]

      for input <- invalid_arrays do
        assert {:error, _} = ExJSON.decode(input), "expected error for #{inspect(input)}"
      end
    end

    test "rejects malformed literals and bare identifiers" do
      invalid_literals = [
        "",
        "   ",
        "\t\r\n",
        "t",
        "tr",
        "tru",
        "true1",
        "True",
        "TRUE",
        "f",
        "fa",
        "fal",
        "fals",
        "False",
        "FALSE",
        "n",
        "nu",
        "nul",
        "Null",
        "NULL",
        "NaN",
        "Infinity",
        "-Infinity",
        "+Infinity",
        "undefined",
        "x",
        "true false"
      ]

      for input <- invalid_literals do
        assert {:error, _} = ExJSON.decode(input), "expected error for #{inspect(input)}"
      end
    end

    test "rejects malformed numbers and binary64 overflows" do
      invalid_numbers = [
        "-",
        "+0",
        "+1",
        ".5",
        "-.5",
        "+.5",
        "0.",
        "-0.",
        "1.",
        "-1.",
        "00",
        "01",
        "-00",
        "-01",
        "--1",
        "1-2",
        "1+2",
        "1.2.3",
        "1e",
        "1E",
        "1e+",
        "1e-",
        "1E+",
        "1E-",
        "1.e1",
        "0.e1",
        "-0.e1",
        "1e2.5",
        "1e2e3",
        "1e++1",
        "1e+-1",
        "0x1",
        "0X1",
        "0b1",
        "1_000",
        "1 2",
        "1e9999",
        "-1e9999",
        "1.8e308",
        "-1.8e308",
        "1.5e+9999",
        "-123123e100000",
        String.duplicate("9", 309) <> ".0",
        "17976931348623159" <> String.duplicate("0", 292) <> ".0"
      ]

      for raw <- invalid_numbers do
        assert {:error, _} = ExJSON.decode(raw), "top-level should reject #{inspect(raw)}"
        assert {:error, _} = ExJSON.decode("[#{raw}]"), "array should reject #{inspect(raw)}"

        assert {:error, _} = ExJSON.decode(~s({"a":#{raw}})),
               "obj should reject #{inspect(raw)}"
      end
    end

    test "rejects malformed objects" do
      invalid_objects = [
        "{",
        "}",
        "{:",
        "{,",
        "{\"a\"",
        "{\"a\":",
        "{\"a\":1",
        "{\"a\":1,",
        "{\"a\":1,}",
        "{,\"a\":1}",
        "{\"a\"::1}",
        "{\"a\" 1}",
        "{\"a\":1 \"b\":2}",
        "{\"a\":1,,\"b\":2}",
        "{a:1}",
        "{'a':1}",
        "{1:2}",
        "{true:1}",
        "{false:1}",
        "{null:1}",
        "{[]:1}",
        "{{}:1}",
        "{\"a\":1}}",
        "{} {}",
        ~S({"a":"b"}#{})
      ]

      for input <- invalid_objects do
        assert {:error, _} = ExJSON.decode(input), "expected error for #{inspect(input)}"
      end
    end

    test "rejects unescaped control chars, invalid escapes, and invalid surrogate pairs" do
      for byte <- 0x00..0x1F do
        raw = <<?", ?a, byte, ?b, ?">>
        assert {:error, _} = ExJSON.decode(raw), "top-level should reject control #{byte}"
        assert {:error, _} = ExJSON.decode("[#{raw}]"), "array should reject control #{byte}"
        assert {:error, _} = ExJSON.decode("{#{raw}:1}"), "key should reject control #{byte}"

        assert {:error, _} = ExJSON.decode("{\"k\":#{raw}}"),
               "val should reject control #{byte}"
      end

      invalid_strings = [
        "\"",
        "\"abc",
        "\"abc\\",
        "'abc'",
        ~S("\a"),
        ~S("\x41"),
        ~S("\0"),
        ~S("\1"),
        ~S("\'"),
        ~S("\v"),
        ~S("\u"),
        ~S("\u1"),
        ~S("\u12"),
        ~S("\u123"),
        ~S("\u123g"),
        ~S("\u123G"),
        ~S("\u-001"),
        ~S("\u+001"),
        ~S("\u 001"),
        ~S("\uD800"),
        ~S("\uDBFF"),
        ~S("\uDC00"),
        ~S("\uDFFF"),
        ~S("\uDC00\uD800"),
        ~S("\uD800\uD800"),
        ~S("\uD800\uDBFF"),
        ~S("\uD800\u0041"),
        ~S("\uD800a"),
        ~S("\uD800\n"),
        ~S("\uD800\""),
        ~S("\uD800\u12"),
        ~S("\uD800\u123g"),
        ~S("\u0041\u123g"),
        ~S("\u0041\u0042\u123g"),
        ~S("\u0041\u0042\u0043\u123g"),
        ~S("\u0041\uD800"),
        ~S("\u0041\u0042\uD800"),
        ~S("\u0041\u0042\u0043\uDC00"),
        ~S("p\u0041\u123g"),
        ~S("p\u0041\u0042\u123g"),
        ~S("p\u0041\u0042\u0043\u123g"),
        ~S("p\u0041\u0042\uD800"),
        <<?", ?\\, ?n, String.duplicate("a", 25)::binary, 0x01, ?">>,
        "\"\\uD800",
        "\"\\uD800\\",
        "\"\\uD800\\u"
      ]

      for raw <- invalid_strings do
        assert {:error, _} = ExJSON.decode(raw), "top-level should reject #{inspect(raw)}"
        assert {:error, _} = ExJSON.decode("[#{raw}]"), "array should reject #{inspect(raw)}"

        assert {:error, _} = ExJSON.decode("{\"k\":#{raw}}"),
               "obj should reject #{inspect(raw)}"
      end
    end

    test "rejects invalid UTF-8, CESU-8 surrogates, non-RFC whitespace, BOM, and comments" do
      invalid_inputs = [
        <<?", 0xED, 0xA0, 0x80, ?">>,
        <<?", 0xED, 0xB0, 0x80, ?">>,
        <<?", 0xED, 0xA0, 0xBD, 0xED, 0xB8, 0x8D, ?">>,
        <<?", 0xC0, 0x80, ?">>,
        <<?", 0xC0, 0xAF, ?">>,
        <<?", 0xF4, 0x90, 0x80, 0x80, ?">>,
        <<?", 0xF8, 0x88, 0x80, 0x80, 0x80, ?">>,
        <<?", 0x80, ?">>,
        <<?", 0xFE, ?">>,
        <<?", 0xFF, ?">>,
        <<?", 0xC3, ?">>,
        <<?", 0xE2, 0x82, ?">>,
        <<?", 0xF0, 0x9F, 0x98, ?">>,
        <<?", ?\\, ?n, 0xFF, ?">>,
        <<?", String.duplicate("a", 16)::binary, 0xFF, ?">>,
        <<?", String.duplicate("a", 16)::binary, 0xFF, ?\\, ?n, ?">>,
        <<?", String.duplicate("a", 16)::binary, ?\\, ?n, 0xFF, ?">>,
        <<?", 0xC3, ?\\, ?n, ?">>,
        <<?{, ?", String.duplicate("k", 10)::binary, 0xFF, ?", ?:, ?1, ?}>>,
        <<?{, ?", ?k, ?", ?:, ?", String.duplicate("v", 16)::binary, 0xFF, ?", ?}>>,
        <<?[, ?", String.duplicate("v", 16)::binary, 0xFF, ?", ?]>>,
        <<?{, ?", 0xFF, ?", ?:, ?1, ?}>>,
        <<?[, ?", 0xFF, ?", ?]>>,
        <<0xEF, 0xBB, 0xBF>>,
        <<0xEF, 0xBB, 0xBF, "{}">>,
        <<0x0C, ?1>>,
        <<0x0B, ?1>>,
        <<0xC2, 0xA0, ?1>>,
        <<0xE2, 0x80, 0xA8, ?1>>,
        <<0xE2, 0x80, 0xA9, ?1>>,
        "/* comment */ 1",
        "// comment\n1",
        "1 // comment",
        "1 /* comment */",
        "\"ok\" \"extra\""
      ]

      for input <- invalid_inputs do
        assert {:error, _} = ExJSON.decode(input), "expected error for #{inspect(input)}"
      end

      assert ExJSON.decode(String.duplicate("[", 5_000)) ==
               {:error, :unexpected_end_of_buffer}

      assert ExJSON.decode(String.duplicate("{\"a\":", 2_000)) ==
               {:error, :unexpected_end_of_buffer}
    end
  end

  describe "large-number DoS resilience, charlists, exceptions, and partial parsing" do
    test "decodes and rejects multi-thousand-digit numbers across top-level, objects, and arrays" do
      nines_5k = String.duplicate("9", 5_000)
      expected_big = String.to_integer(nines_5k)

      assert ExJSON.decode(nines_5k) == {:ok, expected_big}
      assert ExJSON.decode("-" <> nines_5k) == {:ok, -expected_big}
      assert ExJSON.decode(~s({"n":#{nines_5k}})) == {:ok, %{"n" => expected_big}}
      assert ExJSON.decode(~s({"n":-#{nines_5k}})) == {:ok, %{"n" => -expected_big}}

      assert ExJSON.decode("[#{nines_5k},-#{nines_5k}]") ==
               {:ok, [expected_big, -expected_big]}

      frac_nines = "0." <> nines_5k
      assert ExJSON.decode(frac_nines) == {:ok, 1.0}
      assert ExJSON.decode(~s({"f":#{frac_nines}})) == {:ok, %{"f" => 1.0}}
      assert ExJSON.decode("[#{frac_nines}]") == {:ok, [1.0]}

      assert {:error, {:unexpected_token, _}} = ExJSON.decode(~s({"f":#{nines_5k}.5}))
      assert {:error, {:unexpected_token, _}} = ExJSON.decode("[#{nines_5k}.5]")
      assert {:error, {:unexpected_token, _}} = ExJSON.decode(nines_5k <> "e1")

      zeros_5k = String.duplicate("0", 5_000)
      assert ExJSON.decode("0." <> zeros_5k <> "1") == {:ok, 0.0}
      assert ExJSON.decode("1.0e+" <> zeros_5k <> "1") == {:ok, 10.0}
      assert ExJSON.decode("0." <> zeros_5k <> "e99999") == {:ok, 0.0}
    end

    test "returns error tuples and safe exception messages for malformed charlists and bitstrings" do
      malformed_charlists = [
        [?", 0xD800, ?"],
        [-1],
        [?a, :b],
        [?a | ?b],
        [<<0xFF>>]
      ]

      for bad <- malformed_charlists do
        assert ExJSON.decode(bad) == {:error, {:unexpected_token, bad}}

        err =
          assert_raise UnexpectedTokenError, fn ->
            ExJSON.decode!(bad)
          end

        msg = Exception.message(err)
        assert String.valid?(msg)
        assert msg =~ "Invalid JSON - unexpected token"
      end

      for bad_bin <- [<<1::1>>, <<0xFF>>, <<?", 0xFF, ?">>] do
        err =
          assert_raise UnexpectedTokenError, fn ->
            ExJSON.decode!(bad_bin)
          end

        msg = Exception.message(err)
        assert String.valid?(msg)
        assert msg =~ "Invalid JSON - unexpected token"
      end

      assert Exception.message(%UnexpectedTokenError{token: "face0ff"}) ==
               "Invalid JSON - unexpected token >>face0ff<<"

      assert Exception.message(%UnexpectedTokenError{token: ~c"face0ff"}) ==
               "Invalid JSON - unexpected token >>face0ff<<"

      assert Exception.message(%EncoderError{error_info: :invalid_utf8}) ==
               "An error occurred while encoding the JSON object >>invalid_utf8<<"

      assert Exception.message(%EncoderError{error_info: {:custom, 1}}) ==
               "An error occurred while encoding the JSON object >>{:custom, 1}<<"

      assert Exception.message(%EncoderError{error_info: nil}) ==
               "An error occurred while encoding the JSON object"
    end

    test "tracks exact end_pos for partial-prefix Parser.parse/1 across all token shapes" do
      docs = [
        "null",
        "true",
        "false",
        "0",
        "-0",
        "42",
        "-42",
        "99999999999999999999",
        "-99999999999999999999",
        "0.5",
        "-0.5",
        "1.5",
        "1e5",
        "-1e5",
        "9007199254740993.5",
        ~S(""),
        ~S("a"),
        ~S("abcdefg"),
        ~S("abcdefgh"),
        ~S("a\nb\u272d\uD83D\uDE0D"),
        ~S("\u0041\u0042"),
        ~S("\u0041\u0042\u0043"),
        ~S("\u0041\u0042\u0043\u0044"),
        ~S("\u0041\u0042\u0043\u0044\u0045"),
        ~S("\u0041\u0042\u0043\u0044\u0045\u0046\u0047\u0048"),
        ~S("\u0041\u0042\u0043\u0044\u0045\u0046\u0047\u0048\u0049"),
        ~S("p\u0041\u0042\u0043"),
        ~S("p\u0041\u0042\uD83D\uDE0D"),
        ~S("\u0041\u0042\u0043\u0044\u0045\u0046\uD83D\uDE0D"),
        ~S("\u0041\u0042\uD83D\uDE0D\u0043\u0044\u0045\u0046"),
        "\"\\n" <> String.duplicate("x", 35) <> "\"",
        "\"\\n\\n" <>
          String.duplicate("a", 7) <>
          "\\n\\n" <>
          String.duplicate("b", 14) <>
          "\\n\\n\\n" <>
          String.duplicate("c", 28) <>
          "\\n\\n" <>
          String.duplicate("d", 57) <>
          "\\n\\n\"",
        "\"é" <> String.duplicate("a", 45) <> "\"",
        "\"\\né" <> String.duplicate("a", 45) <> "\\n\\n" <> String.duplicate("b", 30) <> "\"",
        "[]",
        "[\n  \"a\",\n  \"b\\nc\",\n  \"éx\",\n  12345678901234567890,\n  0.12345678901234567890\n]",
        "{}",
        "{\"a\":1,\"b\": 2,\"c\": null,\"d\":1.5,\"e\":1e5,\"f\":12345678901234567890,\"é\":3,\"k\\n1\":\"v\\n\\n2\"}",
        "{\n    \"k\\u0041\": \"v\\n1\", \n    \"n\": 12345678901234567890,\n  \"f\": 9007199254740993.5\n  }"
      ]

      for doc <- docs do
        expected = ExJSON.decode!(doc)
        assert Parser.parse(doc <> <<0xFF>>) == {:ok, expected, <<0xFF>>}
      end

      assert {:error, {:unexpected_token, _}} = ExJSON.decode(~s({"a": nullx}))
      assert {:error, {:unexpected_token, _}} = ExJSON.decode(~s({"a":1x}))
      assert {:error, {:unexpected_token, "g\""}} = ExJSON.decode(~S("p\u0041\u0042\u004g"))

      assert {:error, {:unexpected_token, "g\""}} =
               ExJSON.decode(~S("\u0041\u0042\u0043\u0044\u0045\u0046\u0047\u004g"))

      assert Parser.parse("\"πΩ🚀\"" <> <<0xFF>>) == {:ok, "πΩ🚀", <<0xFF>>}

      assert Parser.parse(<<?", ?a, ?\\, ?n, 0xFF, ?", ?x>>) ==
               {:error, {:unexpected_token, <<0xFF, ?", ?x>>}}

      assert Parser.parse(<<?", 0xED, 0xA0, 0x80, ?", ?x>>) ==
               {:error, {:unexpected_token, <<0xED, 0xA0, 0x80, ?", ?x>>}}

      for doc <- [
            ~S({"u":"http:\/\/a\/b\/c\/d","n":1}),
            ~S({"u":"http:\/\/a\/b\/c\/d\/e\/f"}),
            ~S({"a":"x\/y\/z" , "b":"p\/\/q" })
          ] do
        expected = ExJSON.decode!(doc)
        assert Parser.parse(doc <> <<0xFF>>) == {:ok, expected, <<0xFF>>}
      end
    end

    test "decodes object and top-level escaped strings across all SWAR hit offsets and handoffs" do
      # Exercise every escape code, \/\/ coalescing, and 1..8 segments (in-parser 1..4 + handoff 5+).
      cases = [
        {~S({"v":"\/"}), %{"v" => "/"}},
        {~S({"v":"\/\/"}), %{"v" => "//"}},
        {~S({"v":"a\/\/"}), %{"v" => "a//"}},
        {~S({"v":"a\/\/\/b"}), %{"v" => "a///b"}},
        {~S({"v":"a\/\/\/\/b"}), %{"v" => "a////b"}},
        {~S({"v":"a\/b","k":"c\nd\"e\\f\tg\rh\bi\fj"}),
         %{"v" => "a/b", "k" => "c\nd\"e\\f\tg\rh\bi\fj"}},
        {~S({"u":"http:\/\/a\/b\/c\/d\/e\/f\/g","n":2}),
         %{"u" => "http://a/b/c/d/e/f/g", "n" => 2}},
        {~S({"a":"x\/y","a":"p\/\/q"}), %{"a" => "p//q"}},
        {~S({"a":"x\/y\/z\/w\/u" , "b":1}), %{"a" => "x/y/z/w/u", "b" => 1}},
        {~S({"u":"http:\/\/host\/p\u0041\uD83D\uDE0D\/end"}), %{"u" => "http://host/pA😍/end"}},
        {~S({"u":"http:\/\/host\/café\/🚀"}), %{"u" => "http://host/café/🚀"}}
      ]

      for {json, expected} <- cases do
        assert ExJSON.decode!(json) == expected
        assert {:ok, ^expected} = ExJSON.decode(json)
      end

      # Hit first \, second \, closing ", UTF-8, and control bytes at every 7-byte SWAR offset 0..6.
      for p1 <- 0..6, p2 <- 0..6, p3 <- 0..6 do
        s1 = String.duplicate("a", p1)
        s2 = String.duplicate("b", p2)
        s3 = String.duplicate("c", p3)

        obj_json = ~s({"k":"#{s1}\\/#{s2}\\/#{s3}","z":1})
        assert ExJSON.decode!(obj_json) == %{"k" => "#{s1}/#{s2}/#{s3}", "z" => 1}

        obj_end = ~s({"k":"#{s1}\\/#{s2}\\/#{s3}"})
        assert ExJSON.decode!(obj_end) == %{"k" => "#{s1}/#{s2}/#{s3}"}

        # Trigger Parser.String scan_esc_ascii and post-ramp scan_esc_ascii7 exact SWAR jumps.
        ramp = String.duplicate("r", 28)
        top_json = ~s("#{s1}\\n#{s2}\\n#{ramp}#{s3}\\n#{s2}")
        assert ExJSON.decode!(top_json) == "#{s1}\n#{s2}\n#{ramp}#{s3}\n#{s2}"

        arr_json = ~s(["#{s1}\\/#{s2}\\/#{s3}"])
        assert ExJSON.decode!(arr_json) == ["#{s1}/#{s2}/#{s3}"]
      end

      # Handoff from 1..4 simple escapes to valid UTF-8, invalid UTF-8, \u, bad escape, control byte.
      for seg_count <- 1..4 do
        prefix = String.duplicate("ab\\/", seg_count)
        expected_prefix = String.duplicate("ab/", seg_count)

        assert ExJSON.decode!(~s({"k":"#{prefix}éx"})) == %{"k" => expected_prefix <> "éx"}

        assert ExJSON.decode!(~s({"k":"#{prefix}\\u272d"})) ==
                 %{"k" => expected_prefix <> "✭"}

        assert {:error, {:unexpected_token, _}} =
                 ExJSON.decode(<<"{\"k\":\"", prefix::binary, 0xFF, "\"}">>)

        assert {:error, {:unexpected_token, _}} =
                 ExJSON.decode(~s({"k":"#{prefix}\\q"}))

        assert {:error, :unexpected_end_of_buffer} =
                 ExJSON.decode(~s({"k":"#{prefix}\\))

        for pos <- 0..6 do
          pad = String.duplicate("x", pos)

          assert {:error, {:unexpected_token, _}} =
                   ExJSON.decode(<<"{\"k\":\"", prefix::binary, pad::binary, 0x01, "y\"}">>)

          assert {:error, {:unexpected_token, _}} =
                   ExJSON.decode(<<"{\"k\":\"", pad::binary, 0x01, "\\/y\"}">>)

          assert {:error, {:unexpected_token, _}} =
                   ExJSON.decode(<<"{\"k\":\"", pad::binary, "\\/", 0x01, "y\"}">>)

          assert {:error, {:unexpected_token, _}} =
                   ExJSON.decode(<<"\"\\n", pad::binary, 0x01, "zzzzzzz\"">>)
        end
      end
    end

    test "decodes 1..18 batched simple escapes and mid-batch unicode, utf8, and error transitions" do
      # Exact escape counts 1..18 cover 1..7 pending, 8-segment flush, 9..15, 16 double flush, 17..18
      # across 0-byte, 1-byte, and multi-byte gaps and trailing slices.
      escapes = [
        {"\\n\\n", "\n\n"},
        {"\\n", "\n"},
        {"\\\"", "\""},
        {"\\\\", "\\"},
        {"\\/", "/"},
        {"\\t", "\t"},
        {"\\r", "\r"},
        {"\\b", "\b"},
        {"\\f", "\f"}
      ]

      for count <- 1..18, gap <- ["", "x", "abc"], tail <- ["", "z", "end"] do
        {raw_parts, exp_parts} =
          1..count
          |> Enum.map(fn i -> Enum.at(escapes, rem(i - 1, length(escapes))) end)
          |> Enum.unzip()

        raw = Enum.map_join(raw_parts, fn e -> gap <> e end) <> tail
        expected = Enum.map_join(exp_parts, fn e -> gap <> e end) <> tail

        assert ExJSON.decode!(~s("#{raw}")) == expected
        assert ExJSON.decode!(~s(["#{raw}"])) == [expected]
        assert ExJSON.decode!(~s({"k":"#{raw}"})) == %{"k" => expected}
      end

      # Mid-batch transitions after 1..7 pending simple escapes into 1..10 \uXXXX runs, surrogates,
      # UTF-8, and error paths across 0/1/2-byte prefixes.
      for pending <- 1..7 do
        prefix_raw = String.duplicate("a\\n", pending)
        prefix_exp = String.duplicate("a\n", pending)

        for gap <- ["", " ", "hi"], u_count <- [1, 2, 3, 4, 7, 8, 9] do
          u_raw = String.duplicate("\\u03B1", u_count)
          u_exp = String.duplicate("α", u_count)

          assert ExJSON.decode!(~s("#{prefix_raw}#{gap}#{u_raw}z")) ==
                   prefix_exp <> gap <> u_exp <> "z"
        end

        assert ExJSON.decode!(~s("#{prefix_raw} \\uD83D\\uDE0D!")) == prefix_exp <> " 😍!"
        assert ExJSON.decode!(~s("#{prefix_raw}héllo\\nworld")) == prefix_exp <> "héllo\nworld"
        assert {:error, {:unexpected_token, _}} = ExJSON.decode(~s("#{prefix_raw}\\uD800"))
        assert {:error, {:unexpected_token, _}} = ExJSON.decode(~s("#{prefix_raw}\\u123g"))
        assert {:error, {:unexpected_token, _}} = ExJSON.decode(~s("#{prefix_raw}\\q"))
        assert {:error, :unexpected_end_of_buffer} = ExJSON.decode(~s("#{prefix_raw}\\))

        assert {:error, {:unexpected_token, _}} =
                 ExJSON.decode(<<"\"", prefix_raw::binary, 0xFF, "\"">>)
      end

      # Verify 0, fractions, exponents, and integers in both object values and array elements.
      doc =
        ~s({"z":0,"zf":0.5,"ze":0e2,"zE":0E-2,"i":42,"ie":1e2,"if":1.5,"n":-0,"ni":-7,"a":[0,0.5,0e2,0E+3,42,1e2,1.5,-0,-7]})

      assert ExJSON.decode!(doc) == %{
               "z" => 0,
               "zf" => 0.5,
               "ze" => 0.0,
               "zE" => 0.0,
               "i" => 42,
               "ie" => 100.0,
               "if" => 1.5,
               "n" => 0,
               "ni" => -7,
               "a" => [0, 0.5, 0.0, 0.0, 42, 100.0, 1.5, 0, -7]
             }
    end

    test "manual continuation stack handles deep nesting, empty containers, and partial parses" do
      deep_arr = String.duplicate("[", 2_000) <> "1" <> String.duplicate("]", 2_000)
      expected_arr = Enum.reduce(1..2_000, 1, fn _, acc -> [acc] end)
      assert ExJSON.decode!(deep_arr) == expected_arr

      deep_obj = String.duplicate(~s({"a":), 1_000) <> "{}" <> String.duplicate("}", 1_000)
      expected_obj = Enum.reduce(1..1_000, %{}, fn _, acc -> %{"a" => acc} end)
      assert ExJSON.decode!(deep_obj) == expected_obj

      mixed = ~s([{"a":[{},[]],"b":{}},{ },[ ],{"c":{"d":[{"e":"x\\/y"}]}}])

      assert ExJSON.decode!(mixed) == [
               %{"a" => [%{}, []], "b" => %{}},
               %{},
               [],
               %{"c" => %{"d" => [%{"e" => "x/y"}]}}
             ]

      assert Parser.parse(~s({"a":[1,{}]},"trailing")) ==
               {:ok, %{"a" => [1, %{}]}, ~s(,"trailing")}

      assert Parser.parse(~s([{},[]][1])) == {:ok, [%{}, []], "[1]"}
    end

    test "Parser.Unicode handles valid and invalid surrogate pairs" do
      assert UnicodeParser.parse("\\u0000tail") == {:ok, <<0>>, "tail"}
      assert UnicodeParser.parse("\\uFFFF") == {:ok, <<0xEF, 0xBF, 0xBF>>, ""}
      assert UnicodeParser.parse("\\uD800\\uDC00") == {:ok, <<0x10000::utf8>>, ""}
      assert UnicodeParser.parse("\\uDBFF\\uDFFF") == {:ok, <<0x10FFFF::utf8>>, ""}
      assert UnicodeParser.parse("\\uD800\\uD800") == {:error, {:unexpected_token, "\\uD800"}}
      assert UnicodeParser.parse("\\uDC00\\uD800") == {:error, {:unexpected_token, "DC00\\uD800"}}
      assert UnicodeParser.parse("\\uD800\\n") == {:error, {:unexpected_token, "\\n"}}
      assert UnicodeParser.parse("\\uD800\\u12") == {:error, :unexpected_end_of_buffer}
      assert UnicodeParser.parse("\\uD800\\u123g") == {:error, {:unexpected_token, "g"}}
      assert UnicodeParser.parse("\\uD800\\") == {:error, :unexpected_end_of_buffer}
      assert UnicodeParser.parse("\\uD800") == {:error, :unexpected_end_of_buffer}
    end

    test "Encoder round-trips all 32 control characters and IEEE 754 boundary floats" do
      for byte <- 0x00..0x1F do
        s = "x" <> <<byte>> <> "y"
        encoded = ExJSON.encode!(s)
        refute String.contains?(encoded, <<byte>>)
        assert ExJSON.decode!(encoded) == s
      end

      for f <- [
            0.0,
            -0.0,
            5.0e-324,
            2.2250738585072014e-308,
            1.7_976_931_348_623_157e308,
            -1.7_976_931_348_623_157e308
          ] do
        decoded = ExJSON.decode!(ExJSON.encode!(f))
        assert <<decoded::float>> === <<f::float>>
      end
    end
  end
end
