Code.require_file("test_helper.exs", __DIR__)

defmodule JSONDecodeTest do
  defmodule DSL do
    def prefix(bitstring) when is_bitstring(bitstring), do: "bitstring containing "
    def prefix(bitstring) when is_list(bitstring), do: "charlist containing "

    defmacro decodes(name, input, output) do
      quote do
        test "decodes " <> prefix(unquote(input)) <> unquote(name) do
          decode_result = ExJSON.decode(unquote(input))

          case decode_result do
            {:ok, actual} ->
              assert unquote(output) == actual

            decode_result ->
              flunk(
                "Expected {:ok, " <>
                  inspect(unquote(output)) <> "}}, got {" <> inspect(decode_result) <> "}}"
              )
          end
        end
      end
    end

    defmacro cannot_decode(name, input, error_info) do
      quote do
        test "cannot decode " <> prefix(unquote(input)) <> unquote(name) do
          decode_result = ExJSON.decode(unquote(input))

          case decode_result do
            {:error, actual} ->
              assert unquote(error_info) == actual

            decode_result ->
              flunk(
                "Expected {:error," <>
                  inspect(unquote(error_info)) <> "}}, got {" <> inspect(decode_result) <> "}}"
              )
          end
        end
      end
    end
  end

  defmodule BitstringCases do
    use ExUnit.Case, async: true
    import JSONDecodeTest.DSL

    decodes("null", "null", nil)
    decodes("true", "true", true)
    decodes("false", "false", false)

    decodes("empty string", "\"\"", "")
    decodes("simple string", "\"this is a string\"", "this is a string")
    decodes("unicode string", "\"µ¥ ß†®îñ©\"", "µ¥ ß†®îñ©")
    decodes("quotes", "\"I said, \\\"Hi.\\\"\"", "I said, \"Hi.\"")
    decodes("solidi", "\"\\/ \\\\\"", "/ \\")

    decodes(
      "emoji",
      "\"I \\u2665 emoji! So do you \\ud83c\\uddfa\\ud83c\\uddf8!\"",
      "I ♥ emoji! So do you 🇺🇸!"
    )

    decodes(
      "control characters",
      "\"tab\\tnewline\\ncarriage return\\rform feed\\fbackspace\\bend\"",
      "tab\tnewline\ncarriage return\rform feed\fbackspace\bend"
    )

    decodes("duplicate object keys (last wins)", "{\"a\": 1, \"a\": 2}", %{"a" => 2})

    decodes("zero and negative zero", "[0, -0, 0.0, -0.5, 0e5]", [0, 0, 0.0, -0.5, 0.0])

    decodes(
      "long strings across swar boundaries",
      "{\"long_object_key_0123456789\":\"long_object_value_0123456789\\nwith_escape_0123456789\",\"arr\":[\"long_array_element_0123456789\",\"short\"]}",
      %{
        "long_object_key_0123456789" => "long_object_value_0123456789\nwith_escape_0123456789",
        "arr" => ["long_array_element_0123456789", "short"]
      }
    )

    decodes("unicode escape", "\"star -> \\u272d <- star\"", "star -> ✭ <- star")

    decodes("positive integer", "1337", 1337)
    decodes("positive float", "13.37", 13.37)
    decodes("negative integer", "-1337", -1337)
    decodes("negative float", "-13.37", -13.37)

    decodes("integer with exponent", "98e2", 9800)
    decodes("float with positive exponent", "-1.22783E+4", -12_278.3)
    decodes("float with negative exponent", "903.4e-6", 0.0009034)

    decodes("empty object", "{}", Map.new())

    decodes(
      "simple object",
      "{\"result\": \"this is awesome\"}",
      Enum.into([{"result", "this is awesome"}], Map.new())
    )

    decodes("empty array", "  [ ] ", [])
    decodes("simple array", "[1, 2, \"three\", 4]", [1, 2, "three", 4])

    decodes("nested array", " [null, [false, \"five\"], [3, true]] ", [
      nil,
      [false, "five"],
      [3, true]
    ])

    decodes("simple object with string keys", "{\"foo\" : 123}", %{"foo" => 123})

    decodes("simple object containing array", "{\"foo\" : [1,2,3]}", %{"foo" => [1, 2, 3]})

    decodes(
      "simple object containing big array",
      "{
           \"foo\" : [
                       1,
                       2,
                       3
                     ]
      }",
      %{"foo" => [1, 2, 3]}
    )

    decodes(
      "complex object",
      "{
              \"name\": \"Rafaëlla\",
              \"active\": true,
              \"phone\": \"1.415.555.0000\",
              \"balance\": 1.52E+5,
              \"children\": [
                {\"name\": \"Søren\"},
                {\"name\": \"Éloise\"}
              ]
      }",
      Enum.into(
        [
          {"name", "Rafaëlla"},
          {"active", true},
          {"phone", "1.415.555.0000"},
          {"balance", 1.52e+5},
          {"children",
           [
             Enum.into([{"name", "Søren"}], Map.new()),
             Enum.into([{"name", "Éloise"}], Map.new())
           ]}
        ],
        Map.new()
      )
    )

    cannot_decode(
      "simple object with char keys",
      "{'foo' : 123}'",
      {:unexpected_token, "'foo' : 123}'"}
    )

    cannot_decode("bad literal", "nul", {:unexpected_token, "nul"})

    cannot_decode("unterminated string", "\"Not a full string", :unexpected_end_of_buffer)

    cannot_decode(
      "bad Unicode escape",
      "\"bzzt: \\u27qp wrong\"",
      {:unexpected_token, "qp wrong\""}
    )

    cannot_decode("number with trailing .", "889.foo", {:unexpected_token, ".foo"})

    cannot_decode("open brace", "{", :unexpected_end_of_buffer)

    cannot_decode("bad object", "{foo", {:unexpected_token, "foo"})

    cannot_decode("unterminated object", "{\"foo\":\"bar\"", :unexpected_end_of_buffer)

    cannot_decode(
      "multiple value unterminated object",
      "{\"foo\":\"bar\", \"omg\":",
      :unexpected_end_of_buffer
    )

    cannot_decode(
      "object with missing colon",
      "{\"foo\" \"bar\"}",
      {:unexpected_token, "\"bar\"}"}
    )

    cannot_decode("invalid string escape", "\"bad\\xescape\"", {:unexpected_token, "\\xescape\""})
    cannot_decode("unterminated string escape", "\"abc\\", :unexpected_end_of_buffer)
    cannot_decode("unescaped control char", "\"line1\nline2\"", {:unexpected_token, "\nline2\""})

    cannot_decode(
      "invalid utf8 in string",
      <<?", 0xFF, ?">>,
      {:unexpected_token, <<0xFF, ?">>}
    )

    cannot_decode("array with missing comma", "[1 2]", {:unexpected_token, "2]"})
    cannot_decode("array with trailing comma", "[1,]", {:unexpected_token, "]"})
    cannot_decode("array unterminated after comma", "[1,", :unexpected_end_of_buffer)

    cannot_decode(
      "object with missing comma",
      "{\"a\": 1 \"b\": 2}",
      {:unexpected_token, "\"b\": 2}"}
    )

    cannot_decode("object with trailing comma", "{\"a\": 1,}", {:unexpected_token, "}"})
    cannot_decode("object unterminated after comma", "{\"a\": 1,", :unexpected_end_of_buffer)

    cannot_decode(
      "non-json unicode whitespace",
      <<0xC2, 0xA0, ?1>>,
      {:unexpected_token, <<0xC2, 0xA0, ?1>>}
    )

    cannot_decode("leading zero integer", "01", {:unexpected_token, "1"})
    cannot_decode("negative leading zero integer", "-01", {:unexpected_token, "1"})
    cannot_decode("leading zero inside array", "[01]", {:unexpected_token, "1]"})
    cannot_decode("missing exponent digits", "1e", :unexpected_end_of_buffer)
    cannot_decode("missing signed exponent digits", "1e+", :unexpected_end_of_buffer)
    cannot_decode("invalid exponent token", "1eabc", {:unexpected_token, "abc"})
    cannot_decode("float exponent overflow", "1e9999", {:unexpected_token, "1e9999"})
    cannot_decode("float overflow in array", "[1.5e9999]", {:unexpected_token, "1.5e9999"})
    cannot_decode("float overflow in object", "{\"a\":1e9999}", {:unexpected_token, "1e9999"})
    cannot_decode("truncated unicode escape", "\"\\u12", :unexpected_end_of_buffer)
    cannot_decode("lone high surrogate", "\"\\uD83D\"", {:unexpected_token, "\""})

    cannot_decode(
      "high surrogate with non-low follow-up",
      "\"\\uD83D\\u0041\"",
      {:unexpected_token, "\\u0041\""}
    )

    cannot_decode("lone low surrogate", "\"\\uDC00\"", {:unexpected_token, "DC00\""})
    cannot_decode("truncated surrogate pair", "\"\\uD83D\\uDE", :unexpected_end_of_buffer)

    test "handles non-binary bitstrings, partial-prefix UTF-8, and decode!/1 parity" do
      assert ExJSON.decode(<<1::1>>) == {:error, {:unexpected_token, <<1::1>>}}
      assert ExJSON.Parser.String.parse(<<?", "ok", ?", 0xFF>>) == {:ok, "ok", <<0xFF>>}

      assert ExJSON.Parser.String.parse(<<?", 0xFF, ?">>) ==
               {:error, {:unexpected_token, <<0xFF, ?">>}}

      assert ExJSON.decode!("{\"ok\":[1,2.5,true,null]}") == %{"ok" => [1, 2.5, true, nil]}
      assert ExJSON.decode!(~c"[1,2]") == [1, 2]

      assert_raise ExJSON.Decoder.UnexpectedEndOfBufferError, fn ->
        ExJSON.decode!("[1,")
      end

      assert_raise ExJSON.Decoder.UnexpectedTokenError, fn ->
        ExJSON.decode!("{\"a\":1,}")
      end

      assert_raise ExJSON.Decoder.UnexpectedTokenError, fn ->
        ExJSON.decode!(<<?", 0xFF, ?">>)
      end
    end

    test "handles borrow-free SWAR stop positions, adjacent #/quote bytes, and escape ordering" do
      for len <- 0..16 do
        s = String.duplicate("#", len)
        assert ExJSON.decode!(~s({"#{s}":"#{s}","a":["#{s}"]})) == %{s => s, "a" => [s]}
      end

      assert ExJSON.decode!(~s({"ab":"cd","e\\nf":"g\\nh"})) == %{
               "ab" => "cd",
               "e\nf" => "g\nh"
             }

      assert ExJSON.decode!(~s(["ab","c\\nd","e#","f\\u272d"])) == [
               "ab",
               "c\nd",
               "e#",
               "f✭"
             ]

      assert ExJSON.decode(~S({"a":"ok", "b":") <> <<0x01, ?">>) ==
               {:error, {:unexpected_token, <<0x01, ?">>}}

      assert ExJSON.decode(~S({"a":"x) <> <<0x1F>> <> ~S(y"})) ==
               {:error, {:unexpected_token, <<0x1F>> <> ~S(y"})}}

      assert ExJSON.decode!(~s({"k":"Rafaëlla","u":["Éloise","日本語","😍"]})) == %{
               "k" => "Rafaëlla",
               "u" => ["Éloise", "日本語", "😍"]
             }
    end

    test "string scans return constructed values and exact error positions for runs of 0..60 bytes" do
      stops = [
        {"", ""},
        {"\\\"", "\""},
        {"\\\\", "\\"},
        {"\\n", "\n"},
        {"\\u001f", <<0x1F>>},
        {"!", "!"},
        {"#", "#"},
        {"[", "["},
        {"]", "]"},
        {<<0x7F>>, <<0x7F>>},
        {"é", "é"}
      ]

      for {json_prefix, prefix} <- [{"", ""}, {"\\n", "\n"}, {"é", "é"}], len <- 0..60 do
        run = String.duplicate("a", len)

        for {json_stop, stop} <- stops do
          json = "\"" <> json_prefix <> run <> json_stop <> run <> "\""
          value = prefix <> run <> stop <> run

          assert ExJSON.decode(json) == {:ok, value}

          assert ExJSON.decode("{\"k\":#{json},#{json}:[#{json}]}") ==
                   {:ok, %{"k" => value, value => [value]}}
        end

        for bad <- [<<0x00>>, <<0x1F>>, "\n", <<0x80>>, <<0xFF>>],
            open <- ["", "[", "{\"k\":", "{"] do
          rest = bad <> run <> "\""

          assert ExJSON.decode(open <> "\"" <> json_prefix <> run <> rest) ==
                   {:error, {:unexpected_token, rest}}
        end
      end
    end

    test "preserves last-key-wins on duplicate keys across small and large objects" do
      assert ExJSON.decode!(~s({"a":1,"a":2})) == %{"a" => 2}
      assert ExJSON.decode!(~s({"a":1,"b":2,"a":3})) == %{"a" => 3, "b" => 2}
      assert ExJSON.decode!(~s({"a":1,"b":2,"c":3,"a":4})) == %{"a" => 4, "b" => 2, "c" => 3}

      assert ExJSON.decode!(~s({"a":1,"b":2,"c":3,"d":4,"e":5,"a":99})) == %{
               "a" => 99,
               "b" => 2,
               "c" => 3,
               "d" => 4,
               "e" => 5
             }
    end

    test "matches IEEE 754 binary64 bit-exact floats and pretty-printed arrays/objects" do
      floats = [
        "0.0",
        "0.69",
        "1.58",
        "90071992547409.92",
        "9007199254740993.5",
        "0.0000000000000000000001",
        "0.00000000000000000000001"
      ]

      for raw <- floats do
        ref = :erlang.binary_to_float(raw)
        got_obj = ExJSON.decode!(~s({"v":#{raw}}))["v"]
        got_arr = hd(ExJSON.decode!("[#{raw}]"))
        assert <<got_obj::float>> === <<ref::float>>
        assert <<got_arr::float>> === <<ref::float>>
      end

      assert <<-0.0::float>> === <<ExJSON.decode!(~s({"v":-0.0}))["v"]::float>>

      pretty =
        "{\n    \"a\": \"x\", \n    \"b\": [\n      1,\n      2,\n      3,\n      4,\n      5\n    ],\n  \"c\": [\"p\"],\n  \"d\": [\"p\", \"q\"]\n  }"

      assert ExJSON.decode!(pretty) == %{
               "a" => "x",
               "b" => [1, 2, 3, 4, 5],
               "c" => ["p"],
               "d" => ["p", "q"]
             }
    end
  end

  defmodule CharlistCases do
    use ExUnit.Case, async: true
    import JSONDecodeTest.DSL

    decodes("null", ~c"null", nil)
    decodes("true", ~c"true", true)
    decodes("false", ~c"false", false)

    decodes("empty string", ~c"\"\"", "")
    decodes("simple string", ~c"\"this is a string\"", "this is a string")

    decodes("string with quotes", ~c"\"I said, \\\"Hi.\\\"\"", "I said, \"Hi.\"")

    decodes("string with unicode escape", ~c"\"star -> \\u272d <- star\"", "star -> ✭ <- star")

    decodes(
      "emoji",
      ~c"\"I \\u2665 emoji! So do you \\ud83c\\uddfa\\ud83c\\uddf8!\"",
      "I ♥ emoji! So do you 🇺🇸!"
    )

    decodes("positive integer", ~c"1337", 1337)
    decodes("positive float", ~c"13.37", 13.37)
    decodes("negative integer", ~c"-1337", -1337)
    decodes("negative float", ~c"-13.37", -13.37)

    decodes("integer with exponent", ~c"98e2", 9800)
    decodes("float with positive exponent", ~c"-1.22783E+4", -12_278.3)
    decodes("float with negative exponent", ~c"903.4e-6", 0.0009034)

    decodes("empty object", "{}", Map.new())

    decodes(
      "simple object",
      ~c"{\"result\": \"this is awesome\"}",
      Enum.into([{"result", "this is awesome"}], Map.new())
    )

    decodes("empty array", ~c"  [ ] ", [])
    decodes("simple array", ~c" [1, 2, \"three\", 4] ", [1, 2, "three", 4])

    decodes("nested array", ~c"      [null, [false, \"five\"], [3, true]]       ", [
      nil,
      [false, "five"],
      [3, true]
    ])

    decodes("simple object string keys", ~c"{\"foo\" : 123}", %{"foo" => 123})
    decodes("simple object containing array", ~c"{\"foo\" : [1,2,3]}", %{"foo" => [1, 2, 3]})

    decodes(
      "simple object containing big array",
      ~c"""
      {
           "foo" : [
                       1,
                       2,
                       3
                     ]
      }
      """,
      %{"foo" => [1, 2, 3]}
    )

    decodes(
      "complex object",
      ~c"""
      {
              "name": "Jenny",
              "active": true,
              "phone": "1.415.555.0000",
              "balance": 1.52E+5,
              "children": [
                {"name": "Penny"},
                {"name": "Elga"}
              ]
             }
      """,
      Enum.into(
        [
          {"name", "Jenny"},
          {"active", true},
          {"phone", "1.415.555.0000"},
          {"balance", 1.52e+5},
          {"children",
           [
             Enum.into([{"name", "Penny"}], Map.new()),
             Enum.into([{"name", "Elga"}], Map.new())
           ]}
        ],
        Map.new()
      )
    )

    cannot_decode(
      "simple object with char keys",
      ~c"{'foo' : 123}",
      {:unexpected_token, ~c"'foo' : 123}"}
    )

    cannot_decode("bad literal", ~c"nul", {:unexpected_token, ~c"nul"})

    cannot_decode("unterminated string", ~c"\"Not a full string", :unexpected_end_of_buffer)

    cannot_decode(
      "string with bad Unicode escape",
      ~c"\"bzzt: \\u27qp wrong\"",
      {:unexpected_token, ~c"qp wrong\""}
    )

    cannot_decode("number with trailing .", ~c"889.foo", {:unexpected_token, ~c".foo"})

    cannot_decode("open brace", ~c"{", :unexpected_end_of_buffer)

    cannot_decode("bad object", ~c"{foo", {:unexpected_token, ~c"foo"})

    cannot_decode("unterminated object", ~c"{\"foo\":\"bar\"", :unexpected_end_of_buffer)

    cannot_decode(
      "multiple value unterminated object",
      ~c"{\"foo\":\"bar\", \"omg\":",
      :unexpected_end_of_buffer
    )

    cannot_decode(
      "object with missing colon",
      ~c"{\"foo\" \"bar\"}",
      {:unexpected_token, ~c"\"bar\"}"}
    )
  end

  defmodule SurrogatePairsCases do
    use ExUnit.Case, async: true
    import JSONDecodeTest.DSL

    decodes("one emoji in bitstring", "\"\\ud83d\\ude0d\"", "😍")
    decodes("uppercase surrogate pair in bitstring", "\"\\uD83D\\uDE0D\"", "😍")

    test "Parser.Unicode handles uppercase surrogate pairs and rejects lone surrogates" do
      assert ExJSON.Parser.Unicode.parse("\\uD83D\\uDE0D!") == {:ok, "😍", "!"}
      assert ExJSON.Parser.Unicode.parse("\\uDC00") == {:error, {:unexpected_token, "DC00"}}
      assert ExJSON.Parser.Unicode.parse("\\uD83D") == {:error, :unexpected_end_of_buffer}
    end

    decodes(
      "several emojis together in bitstring",
      "\"\\ud83d\\ude19\\ud83d\\udc8b\\ud83d\\udc60\\ud83d\\udc96\\ud83d\\udca3\\ud83d\\ude3b\"",
      "😙💋👠💖💣😻"
    )

    decodes("one emoji in charlist", ~c"\"\\ud83d\\ude0d\"", "😍")

    decodes(
      "several emojis together in charlist",
      ~c"\"\\ud83d\\ude19\\ud83d\\udc8b\\ud83d\\udc60\\ud83d\\udc96\\ud83d\\udca3\\ud83d\\ude3b\"",
      "😙💋👠💖💣😻"
    )
  end

  defmodule LoggerCases do
    use ExUnit.Case, async: false
    require Logger
    import ExJSON.Logger

    setup do
      original = Application.fetch_env(:json, :log_level)

      on_exit(fn ->
        case original do
          {:ok, value} -> Application.put_env(:json, :log_level, value)
          :error -> Application.delete_env(:json, :log_level)
        end
      end)

      :ok
    end

    test "allowed_levels and enabled? respect configured :log_level" do
      Application.put_env(:json, :log_level, :error)
      assert ExJSON.Logger.allowed_levels() == [:error]
      assert ExJSON.Logger.enabled?(:error)
      refute ExJSON.Logger.enabled?(:warn)
      refute ExJSON.Logger.enabled?(:info)
      refute ExJSON.Logger.enabled?(:debug)

      Application.put_env(:json, :log_level, :debug)
      assert ExJSON.Logger.allowed_levels() == [:error, :warn, :info, :debug]
      assert ExJSON.Logger.enabled?(:debug)
    end

    test "log macro does not evaluate message expression when disabled" do
      Application.put_env(:json, :log_level, :error)

      assert :ok ==
               log(:debug, fn ->
                 send(self(), :closure_called)
                 "debug"
               end)

      assert :ok == log(:debug, inspect(send(self(), :expr_evaluated)))

      refute_received :closure_called
      refute_received :expr_evaluated
    end

    test "decode!/1 logs malformed bitstrings and charlists safely when debug logging is enabled" do
      Application.put_env(:json, :log_level, :debug)

      assert_raise ExJSON.Decoder.UnexpectedTokenError, fn ->
        ExJSON.decode!(<<1::1>>)
      end

      assert_raise ExJSON.Decoder.UnexpectedTokenError, fn ->
        ExJSON.decode!([?a, :b])
      end
    end
  end
end
