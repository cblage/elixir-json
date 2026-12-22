Code.require_file("test_helper.exs", __DIR__)

defmodule JSONEncodeTest do
  use ExUnit.Case, async: true

  test "convert keyword with string into correct JSON" do
    assert ExJSON.encode(result: "this will be a elixir result") ==
             {:ok, "{\"result\":\"this will be a elixir result\"}"}
  end

  test "convert keyword with charlist into correct JSON" do
    assert ExJSON.encode(result: ~c"this will not be a string") ==
             {:ok,
              "{\"result\":[116,104,105,115,32,119,105,108,108,32,110,111,116,32,98,101,32,97,32,115,116,114,105,110,103]}"}
  end

  test "convert complex keyword into correct JSON" do
    assert ExJSON.encode(
             this_is_null: nil,
             this_is_false: false,
             this_is_a_number: 1234,
             this_is_an_array: ["a", :b, "c"],
             this_is_a_subobject: [
               omg: 1337,
               sub_sub_array: [1, 2, 3],
               sub_sub_object: [woot: 123]
             ]
           ) ==
             {:ok,
              "{\"this_is_null\":null,\"this_is_false\":false,\"this_is_a_number\":1234,\"this_is_an_array\":[\"a\",\"b\",\"c\"],\"this_is_a_subobject\":{\"omg\":1337,\"sub_sub_array\":[1,2,3],\"sub_sub_object\":{\"woot\":123}}}"}
  end

  test "convert HashDict into correct JSON" do
    acc = Map.new()
    acc = Map.put(acc, "null", nil)
    acc = Map.put(acc, "false", false)
    acc = Map.put(acc, "string", "this will be a string")
    acc = Map.put(acc, "number", 1234)
    acc = Map.put(acc, "array", ["a", :b, "c"])

    acc =
      Map.put(
        acc,
        "object",
        omg: 1337,
        sub_sub_array: [1, 2, 3],
        sub_sub_object: [woot: 123]
      )

    assert {:ok, encoded} = ExJSON.encode(acc)

    assert ExJSON.decode(encoded) ==
             {:ok,
              %{
                "array" => ["a", "b", "c"],
                "false" => false,
                "null" => nil,
                "number" => 1234,
                "object" => %{
                  "omg" => 1337,
                  "sub_sub_array" => [1, 2, 3],
                  "sub_sub_object" => %{"woot" => 123}
                },
                "string" => "this will be a string"
              }}
  end

  test "convert keyword with '\\' into correct JSON" do
    assert ExJSON.encode(result: "\\n") == {:ok, "{\"result\":\"\\\\n\"}"}
  end

  test "convert keyword with '/' into correct JSON" do
    assert ExJSON.encode(result: "foo/") == {:ok, "{\"result\":\"foo/\"}"}
  end

  test "convert maps into correct JSON" do
    assert {:ok, encoded} = ExJSON.encode(%{a: 1, b: %{b1: 21}})
    assert ExJSON.decode(encoded) == {:ok, %{"a" => 1, "b" => %{"b1" => 21}}}
  end

  # Simple struct for testing
  defmodule User do
    defstruct name: "John", age: 27
  end

  test "returns Protocol.UndefinedError for non-derived structs" do
    assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} = ExJSON.encode(%User{})
    assert_raise Protocol.UndefinedError, fn -> ExJSON.encode!(%User{}) end
  end

  test "convert floats, tuples, empty containers, and utf8 strings into correct JSON" do
    assert ExJSON.encode(0.0) == {:ok, "0.0"}
    assert ExJSON.encode(13.37) == {:ok, "13.37"}
    assert ExJSON.encode({}) == {:ok, "[]"}
    assert ExJSON.encode({1, :two, "three"}) == {:ok, "[1,\"two\",\"three\"]"}
    assert ExJSON.encode(%{}) == {:ok, "{}"}
    assert ExJSON.encode([]) == {:ok, "[]"}
    assert ExJSON.encode("Rafaëlla 🇺🇸 ✭") == {:ok, "\"Rafaëlla 🇺🇸 ✭\""}
  end

  test "escapes quotes, backslashes, and ascii control characters" do
    input = "\"\\\b\f\n\r\t" <> <<0x00, 0x0B, 0x1F>>
    assert ExJSON.encode(input) == {:ok, "\"\\\"\\\\\\b\\f\\n\\r\\t\\u0000\\u000B\\u001F\""}
    assert ExJSON.decode!(ExJSON.encode!(input)) == input
  end

  test "delegates derived structs and non-built-in terms through ExJSON.Encoder protocol" do
    derived = %ExJSON.EncoderTestSupport.DerivedAll{id: 1, name: "John", inserted_at: nil}
    assert {:ok, encoded} = ExJSON.encode(%{users: [derived]})

    assert ExJSON.decode(encoded) ==
             {:ok,
              %{
                "users" => [
                  %{"id" => 1, "inserted_at" => nil, "name" => "John"}
                ]
              }}

    assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
             ExJSON.encode(%{users: [%User{}]})

    pid = self()

    assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} = ExJSON.encode(pid)

    assert_raise Protocol.UndefinedError, fn ->
      ExJSON.Encoder.encode(pid)
    end
  end

  test "returns and propagates errors for invalid utf8 binaries and non-binary bitstrings" do
    assert ExJSON.encode(<<0xFF>>) == {:error, :invalid_utf8}
    assert ExJSON.Encoder.encode(<<0xFF>>) == {:error, :invalid_utf8}
    assert ExJSON.encode(%{nested: [<<0xFF>>]}) == {:error, :invalid_utf8}
    assert ExJSON.encode(<<1::1>>) == {:error, :invalid_bitstring}
    assert ExJSON.Encoder.encode(<<1::1>>) == {:error, :invalid_bitstring}
    assert ExJSON.encode([<<1::1>>]) == {:error, :invalid_bitstring}

    assert_raise ExJSON.Encoder.Error, ~r/invalid_utf8/, fn ->
      ExJSON.encode!(%{nested: <<0xFF>>})
    end

    assert_raise ExJSON.Encoder.Error, ~r/invalid_bitstring/, fn ->
      ExJSON.encode!(<<1::1>>)
    end
  end

  test "direct ExJSON.Encoder.encode/1 matches ExJSON.encode/1 for built-in types" do
    for term <- [
          nil,
          true,
          false,
          :atom,
          42,
          3.14,
          "",
          "hello\n",
          [1, 2],
          {1, 2},
          [a: 1],
          %{a: 1}
        ] do
      assert ExJSON.Encoder.encode(term) == ExJSON.encode(term)
    end
  end

  test "handles escape boundaries, escaped keys, and mixed lists starting with keyword pairs" do
    for str <- [
          "",
          "\"start",
          "end\"",
          "\"\"\\\\\n\t",
          "Rafaëlla\n\"🇺🇸\"\t✭",
          "\n" <> String.duplicate("a", 80) <> "\"\"\\" <> String.duplicate("b", 80) <> "\n",
          String.duplicate("a", 20) <> "\n" <> String.duplicate("π", 40) <> "\"end"
        ] do
      encoded = ExJSON.encode!(str)
      assert ExJSON.decode!(encoded) == str
      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(str)) == encoded
    end

    assert ExJSON.encode(%{"a\"b\nc" => 1}) == {:ok, "{\"a\\\"b\\nc\":1}"}
    assert ExJSON.encode(%{:"a\"b" => 1}) == {:ok, "{\"a\\\"b\":1}"}
    assert ExJSON.encode(%{nil => 1}) == {:ok, "{\"nil\":1}"}
    assert ExJSON.encode([{:a, 1}, 2]) == {:ok, "[[\"a\",1],2]"}
  end

  test "rejects malformed UTF-8 sequences across values, keys, and adjacent elements" do
    invalid_inputs = [
      <<0xC3>>,
      <<0x80>>,
      <<0xC0, 0xAF>>,
      [<<0xC3>>, <<0x80>>],
      %{<<0xFF>> => 1},
      <<"a\n", 0xFF, "\"b">>
    ]

    for input <- invalid_inputs do
      assert ExJSON.encode(input) == {:error, :invalid_utf8}
    end
  end

  test "encodes inline leaf values inside maps, keyword lists, and arrays" do
    term = %{
      "empty" => "",
      "escaped" => "a\"b\\c\nd",
      "int" => 42,
      "float" => 1.5,
      "nil" => nil,
      "true" => true,
      "false" => false,
      "arr" => ["", "x\ny", 1, 2.5, nil, true, false]
    }

    assert ExJSON.decode!(ExJSON.encode!(term)) == term

    kw = [empty: "", str: "a\"b", int: 7, flt: 0.25, n: nil, t: true, f: false]

    assert ExJSON.encode!(kw) ==
             ~s({"empty":"","str":"a\\"b","int":7,"flt":0.25,"n":null,"t":true,"f":false})

    assert ExJSON.encode(%{"ok" => <<0xFF>>}) == {:error, :invalid_utf8}
    assert ExJSON.encode(["ok", <<0xFF>>]) == {:error, :invalid_utf8}
  end

  test "encode_to_iodata/1 and encode_to_iodata!/1 match encode/1 and validate UTF-8" do
    terms = [
      nil,
      true,
      false,
      :atom,
      42,
      -3.14,
      "",
      "a",
      "abcdefg",
      "abcdefgh",
      "a\né\"b\\c",
      "é\"b",
      "Rafaëlla 🇺🇸 ✭",
      [1, 2, "", "x\ny", 3.5, nil, true, false, %{}],
      {1, :two, "three"},
      [a: 1, b: "ok"],
      %{
        "" => 1,
        "k" => "v",
        "u" => "é\n\"",
        "nested" => [%ExJSON.EncoderTestSupport.DerivedAll{id: 1, name: "John", inserted_at: nil}]
      }
    ]

    for term <- terms do
      {:ok, iodata} = ExJSON.encode_to_iodata(term)
      assert IO.iodata_to_binary(iodata) == ExJSON.encode!(term)
      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(term)) == ExJSON.encode!(term)
    end

    for invalid <- [
          <<0xFF>>,
          <<0xC3>>,
          "a\n" <> <<0xFF>> <> "\"b",
          "a\n" <> String.duplicate("x", 80) <> <<0xFF>>,
          "\n" <> String.duplicate("x", 80) <> <<0xFF>>,
          "é" <> <<0xFF>>,
          ["ok", <<0xFF>>],
          %{<<0xFF>> => 1},
          %{"ok" => <<0xFF>>},
          [a: <<0xFF>>],
          {<<0xFF>>},
          %ExJSON.EncoderTestSupport.DerivedAll{id: 1, name: <<0xFF>>, inserted_at: nil}
        ] do
      assert ExJSON.encode_to_iodata(invalid) == {:error, :invalid_utf8}
      assert ExJSON.encode(invalid) == {:error, :invalid_utf8}

      assert_raise ExJSON.Encoder.Error, ~r/invalid_utf8/, fn ->
        ExJSON.encode_to_iodata!(invalid)
      end
    end

    for bad_bits <- [
          <<1::1>>,
          [<<1::1>>],
          %ExJSON.EncoderTestSupport.DerivedAll{id: 1, name: <<1::1>>, inserted_at: nil}
        ] do
      assert ExJSON.encode_to_iodata(bad_bits) == {:error, :invalid_bitstring}

      assert_raise ExJSON.Encoder.Error, ~r/invalid_bitstring/, fn ->
        ExJSON.encode_to_iodata!(bad_bits)
      end
    end
  end

  test "short-string SWAR scan handles every ASCII byte at every position for lengths 1..8" do
    for len <- 1..8, byte <- [0x00, 0x08, 0x0A, 0x1F, 0x20, ?!, ?", ?#, ?[, ?\\, ?], 0x7F] do
      for pos <- 0..(len - 1) do
        s = String.duplicate("a", pos) <> <<byte>> <> String.duplicate("a", len - pos - 1)
        encoded = ExJSON.encode!(s)
        iodata = ExJSON.encode_to_iodata!(s)
        assert IO.iodata_to_binary(iodata) == encoded
        assert ExJSON.decode!(encoded) == s
      end
    end
  end

  test "string scan matches a byte-wise reference at every position for lengths 0..64" do
    escape = fn s ->
      for <<c <- s>>, into: "" do
        case c do
          ?" -> "\\\""
          ?\\ -> "\\\\"
          ?\n -> "\\n"
          c when c < 0x20 -> "\\u00" <> Base.encode16(<<c>>)
          c -> <<c>>
        end
      end
    end

    for len <- 0..64, pos <- 0..len do
      left = String.duplicate("a", pos)
      right = String.duplicate("b", len - pos)

      for insert <- ["", "\"", "\\", "\n", <<0x00>>, <<0x1F>>, "!", "#", "[", "]", <<0x7F>>, "é"] do
        s = left <> insert <> right
        json = "\"" <> escape.(s) <> "\""

        assert ExJSON.encode!([s, s]) == "[#{json},#{json}]"
        assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(%{s => s})) == "{#{json}:#{json}}"
      end

      for insert <- [<<0x80>>, <<0xC3>>, <<0xFF>>] do
        assert ExJSON.encode(left <> insert <> right) == {:error, :invalid_utf8}
      end
    end
  end

  test "small-integer lookup boundaries match across top-level, arrays, maps, and keyword lists" do
    ints = [-1, 0, 1, 42, 255, 256, 1000]

    for n <- ints do
      expected = Integer.to_string(n)
      assert ExJSON.encode!(n) == expected
      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(n)) == expected
      assert ExJSON.encode!([n, n]) == "[#{expected},#{expected}]"

      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!([n, n])) ==
               "[#{expected},#{expected}]"

      assert ExJSON.encode!(%{"n" => n}) == ~s({"n":#{expected}})

      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(%{"n" => n})) ==
               ~s({"n":#{expected}})

      assert ExJSON.encode!(n: n) == ~s({"n":#{expected}})
    end
  end

  test "large-string SWAR escaping handles newline coalescing, 7/14/28-byte spans, and UTF-8 tails" do
    cases = [
      "\n" <> String.duplicate("a", 80),
      "\n\n" <> String.duplicate("b", 80),
      "\n\n\n" <> String.duplicate("c", 80),
      "prefix\n\n" <> String.duplicate("d", 70) <> "\n\n",
      "p\n" <>
        String.duplicate("x", 7) <>
        "\n\n" <>
        String.duplicate("y", 14) <>
        "\n\n\n" <>
        String.duplicate("z", 28) <>
        "\"" <>
        String.duplicate("w", 29) <>
        "\\" <> <<0x00, 0x1F>> <> String.duplicate("q", 56),
      "\n" <> String.duplicate("a", 75) <> "héllo",
      "\n" <> String.duplicate("a", 75) <> "héllo\n\nworld\n",
      "é" <> String.duplicate("a", 75) <> "\n\n" <> String.duplicate("b", 40) <> "\n\n\n"
    ]

    for s <- cases do
      encoded = ExJSON.encode!(s)
      iodata = ExJSON.encode_to_iodata!(s)
      assert IO.iodata_to_binary(iodata) == encoded
      assert ExJSON.decode!(encoded) == s
    end

    for offset <- [0, 7, 14, 28, 70] do
      bad = "\n" <> String.duplicate("a", offset) <> <<0xFF>> <> String.duplicate("b", 70)
      assert ExJSON.encode(bad) == {:error, :invalid_utf8}
      assert ExJSON.encode_to_iodata(bad) == {:error, :invalid_utf8}
    end
  end

  test "long-string SWAR scan handles 28-byte threshold, escapes, UTF-8 boundaries, and invalid UTF-8" do
    # Pure ASCII lengths across 27/28/35/42/49/55/56/63/64 byte chunk boundaries
    for len <- [27, 28, 29, 34, 35, 41, 42, 48, 49, 55, 56, 57, 63, 64] do
      s = String.duplicate("a", len)
      assert ExJSON.encode!(s) == "\"" <> s <> "\""
      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(s)) == "\"" <> s <> "\""
    end

    # Escapes and multi-byte UTF-8 at every byte offset across 28+14+7+6-byte chunks
    for pos <- [0, 1, 6, 7, 13, 14, 20, 21, 27, 28, 34, 35, 41, 42, 48, 49, 54, 55] do
      for insert <- [<<0x00>>, <<0x1F>>, "\"", "\\", "\n", "é", "🚀"] do
        s = String.duplicate("a", pos) <> insert <> String.duplicate("b", 56 - pos)
        encoded = ExJSON.encode!(s)
        assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(s)) == encoded
        assert ExJSON.decode!(encoded) == s
      end

      bad = String.duplicate("a", pos) <> <<0xFF>> <> String.duplicate("b", 56 - pos)
      assert ExJSON.encode(bad) == {:error, :invalid_utf8}
      assert ExJSON.encode_to_iodata(bad) == {:error, :invalid_utf8}
    end

    # Escape before invalid UTF-8 inside a 28..63-byte string
    bad_mixed = String.duplicate("a", 5) <> "\"" <> String.duplicate("b", 30) <> <<0xFF>>
    assert ExJSON.encode(bad_mixed) == {:error, :invalid_utf8}
    assert ExJSON.encode_to_iodata(bad_mixed) == {:error, :invalid_utf8}
  end

  test "arrays of maps and structs encode consistently across empty and non-empty elements" do
    cases = [
      [%{}],
      [%{}, %{}],
      [%{"a" => 1}, %{}, %{"b" => "long-ascii-string-over-twenty-eight-bytes"}],
      [%{}, %{"x" => [%{"y" => 2}, %{}]}],
      [
        %ExJSON.EncoderTestSupport.DerivedAll{id: 1, name: "Ada", inserted_at: nil},
        %{},
        %{"ok" => true}
      ]
    ]

    for input <- cases do
      encoded = ExJSON.encode!(input)
      iodata = ExJSON.encode_to_iodata!(input)
      assert IO.iodata_to_binary(iodata) == encoded
      assert {:ok, _} = ExJSON.decode(encoded)
    end
  end

  test "UTF-8 forward SWAR escaping handles unescaped, 1-byte spans, 28/14/7 chunks, and >256-byte transitions" do
    # Pure UTF-8 strings (no escapes) at pos == 0 and pos > 0 across 1..80 byte lengths.
    for prefix <- ["", "a", String.duplicate("a", 30)],
        utf8 <- ["é", "日本語", String.duplicate("é", 20), String.duplicate("🚀", 15)] do
      s = prefix <> utf8
      encoded = ExJSON.encode!(s)
      iodata = ExJSON.encode_to_iodata!(s)
      assert encoded == "\"" <> s <> "\""
      assert IO.iodata_to_binary(iodata) == encoded
      assert ExJSON.decode!(encoded) == s
    end

    # UTF-8 strings with escapes spanning 0, 1, 7, 14, 28, and >256 byte runs plus every escape kind.
    cases = [
      "é\n\n" <> "x" <> "\\n\\n" <> "\"a\\b" <> "\tc\rd\be\f" <> <<0x00, 0x1F>> <> "Ω",
      "é" <>
        String.duplicate("α", 16) <>
        "\n\n" <>
        "z" <>
        "\n" <>
        "q" <>
        "\"" <>
        "w" <>
        "\\" <>
        String.duplicate("β", 10) <>
        "\n",
      "é" <> String.duplicate("a", 28) <> "\n" <> String.duplicate("b", 14) <> "\"" <> "x",
      "\n" <> String.duplicate("a", 300) <> "héllo\n\n\"x\\y" <> <<0x01>> <> "end",
      "\n" <> String.duplicate("a", 300) <> "héllo"
    ]

    for s <- cases do
      encoded = ExJSON.encode!(s)
      iodata = ExJSON.encode_to_iodata!(s)
      assert IO.iodata_to_binary(iodata) == encoded
      assert ExJSON.decode!(encoded) == s
    end

    # Invalid UTF-8 after >256-byte ASCII-escape prefix must still return {:error, :invalid_utf8}.
    bad_far = "\n" <> String.duplicate("a", 300) <> <<0xFF>> <> "tail"
    assert ExJSON.encode(bad_far) == {:error, :invalid_utf8}
    assert ExJSON.encode_to_iodata(bad_far) == {:error, :invalid_utf8}
  end
end
