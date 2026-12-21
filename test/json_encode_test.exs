Code.require_file("test_helper.exs", __DIR__)

defmodule JSONEncodeTest do
  use ExUnit.Case, async: true

  test "convert keyword with string into correct JSON" do
    assert ElixirJSON.encode(result: "this will be a elixir result") ==
             {:ok, "{\"result\":\"this will be a elixir result\"}"}
  end

  test "convert keyword with charlist into correct JSON" do
    assert ElixirJSON.encode(result: ~c"this will not be a string") ==
             {:ok,
              "{\"result\":[116,104,105,115,32,119,105,108,108,32,110,111,116,32,98,101,32,97,32,115,116,114,105,110,103]}"}
  end

  test "convert complex keyword into correct JSON" do
    assert ElixirJSON.encode(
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

    assert {:ok, encoded} = ElixirJSON.encode(acc)

    assert ElixirJSON.decode(encoded) ==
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
    assert ElixirJSON.encode(result: "\\n") == {:ok, "{\"result\":\"\\\\n\"}"}
  end

  test "convert keyword with '/' into correct JSON" do
    assert ElixirJSON.encode(result: "foo/") == {:ok, "{\"result\":\"foo/\"}"}
  end

  test "convert maps into correct JSON" do
    assert {:ok, encoded} = ElixirJSON.encode(%{a: 1, b: %{b1: 21}})
    assert ElixirJSON.decode(encoded) == {:ok, %{"a" => 1, "b" => %{"b1" => 21}}}
  end

  # Simple struct for testing
  defmodule User do
    defstruct name: "John", age: 27
  end

  test "convert a default struct into correct JSON" do
    assert {:ok, encoded} = ElixirJSON.encode(%User{})

    assert ElixirJSON.decode(encoded) ==
             {:ok, %{"__struct__" => "Elixir.JSONEncodeTest.User", "age" => 27, "name" => "John"}}
  end

  test "convert floats, tuples, empty containers, and utf8 strings into correct JSON" do
    assert ElixirJSON.encode(0.0) == {:ok, "0.0"}
    assert ElixirJSON.encode(13.37) == {:ok, "13.37"}
    assert ElixirJSON.encode({}) == {:ok, "[]"}
    assert ElixirJSON.encode({1, :two, "three"}) == {:ok, "[1,\"two\",\"three\"]"}
    assert ElixirJSON.encode(%{}) == {:ok, "{}"}
    assert ElixirJSON.encode([]) == {:ok, "[]"}
    assert ElixirJSON.encode("Rafaëlla 🇺🇸 ✭") == {:ok, "\"Rafaëlla 🇺🇸 ✭\""}
  end

  test "escapes quotes, backslashes, and ascii control characters" do
    input = "\"\\\b\f\n\r\t" <> <<0x00, 0x0B, 0x1F>>
    assert ElixirJSON.encode(input) == {:ok, "\"\\\"\\\\\\b\\f\\n\\r\\t\\u0000\\u000B\\u001F\""}
    assert ElixirJSON.decode!(ElixirJSON.encode!(input)) == input
  end

  test "delegates structs and non-built-in terms through ElixirJSON.Encoder protocol fallback" do
    assert {:ok, encoded} = ElixirJSON.encode(%{users: [%User{}]})

    assert ElixirJSON.decode(encoded) ==
             {:ok,
              %{
                "users" => [
                  %{"__struct__" => "Elixir.JSONEncodeTest.User", "age" => 27, "name" => "John"}
                ]
              }}

    pid = self()
    assert ElixirJSON.encode(pid) == {:ok, "\"#{inspect(pid)}\""}
    assert ElixirJSON.Encoder.encode(pid) == ElixirJSON.encode(pid)
  end

  test "returns and propagates errors for invalid utf8 binaries and non-binary bitstrings" do
    assert ElixirJSON.encode(<<0xFF>>) == {:error, :invalid_utf8}
    assert ElixirJSON.Encoder.encode(<<0xFF>>) == {:error, :invalid_utf8}
    assert ElixirJSON.encode(%{nested: [<<0xFF>>]}) == {:error, :invalid_utf8}
    assert ElixirJSON.encode(<<1::1>>) == {:error, :invalid_bitstring}
    assert ElixirJSON.Encoder.encode(<<1::1>>) == {:error, :invalid_bitstring}
    assert ElixirJSON.encode([<<1::1>>]) == {:error, :invalid_bitstring}

    assert_raise ElixirJSON.Encoder.Error, ~r/invalid_utf8/, fn ->
      ElixirJSON.encode!(%{nested: <<0xFF>>})
    end

    assert_raise ElixirJSON.Encoder.Error, ~r/invalid_bitstring/, fn ->
      ElixirJSON.encode!(<<1::1>>)
    end
  end

  test "direct ElixirJSON.Encoder.encode/1 matches ElixirJSON.encode/1 for built-in types" do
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
      assert ElixirJSON.Encoder.encode(term) == ElixirJSON.encode(term)
    end
  end

  test "handles escape boundaries, escaped keys, and mixed lists starting with keyword pairs" do
    for str <- ["", "\"start", "end\"", "\"\"\\\\\n\t", "Rafaëlla\n\"🇺🇸\"\t✭"] do
      encoded = ElixirJSON.encode!(str)
      assert ElixirJSON.decode!(encoded) == str
    end

    assert ElixirJSON.encode(%{"a\"b\nc" => 1}) == {:ok, "{\"a\\\"b\\nc\":1}"}
    assert ElixirJSON.encode(%{:"a\"b" => 1}) == {:ok, "{\"a\\\"b\":1}"}
    assert ElixirJSON.encode(%{nil => 1}) == {:ok, "{null:1}"}
    assert ElixirJSON.encode([{:a, 1}, 2]) == {:ok, "[[\"a\",1],2]"}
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
      assert ElixirJSON.encode(input) == {:error, :invalid_utf8}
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

    assert ElixirJSON.decode!(ElixirJSON.encode!(term)) == term

    kw = [empty: "", str: "a\"b", int: 7, flt: 0.25, n: nil, t: true, f: false]

    assert ElixirJSON.encode!(kw) ==
             ~s({"empty":"","str":"a\\"b","int":7,"flt":0.25,"n":null,"t":true,"f":false})

    assert ElixirJSON.encode(%{"ok" => <<0xFF>>}) == {:error, :invalid_utf8}
    assert ElixirJSON.encode(["ok", <<0xFF>>]) == {:error, :invalid_utf8}
  end
end
