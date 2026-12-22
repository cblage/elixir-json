defmodule ExJSON.StreamTest do
  use ExUnit.Case, async: true

  alias ExJSON.Decoder.Error, as: DecoderError
  alias ExJSON.Decoder.UnexpectedEndOfBufferError
  alias ExJSON.Decoder.UnexpectedTokenError
  alias ExJSON.OrderedObject

  describe "ExJSON.Stream.decode_many/2 and decode_many!/2" do
    test "decodes NDJSON, whitespace-separated, and concatenated JSON values" do
      ndjson = ~S({"a":1}) <> "\n" <> ~S({"b":[2,3]}) <> "\n" <> ~S("hi") <> "\n42\ntrue\nnull\n"

      expected = [%{"a" => 1}, %{"b" => [2, 3]}, "hi", 42, true, nil]
      assert {:ok, ^expected} = ExJSON.Stream.decode_many(ndjson)
      assert ExJSON.Stream.decode_many!(ndjson) == expected

      concat = ~S({"a":1}{"b":2}[3][4]"x""y")
      assert ExJSON.Stream.decode_many!(concat) == [%{"a" => 1}, %{"b" => 2}, [3], [4], "x", "y"]

      assert ExJSON.Stream.decode_many("") == {:ok, []}
      assert ExJSON.Stream.decode_many("  \n\t\r\n ") == {:ok, []}
      assert ExJSON.Stream.decode_many!(["1 ", "2 ", "3"]) == [1, 2, 3]
    end

    test "rejects malformed or unseparated tokens without returning partial success" do
      assert {:error, {:unexpected_token, _}} = ExJSON.Stream.decode_many("truefoo")
      assert {:error, {:unexpected_token, _}} = ExJSON.Stream.decode_many("123abc")
      assert {:error, {:unexpected_token, _}} = ExJSON.Stream.decode_many("}")
      assert {:error, :unexpected_end_of_buffer} = ExJSON.Stream.decode_many(~S({"a":1}{"b":))

      assert_raise UnexpectedTokenError, fn -> ExJSON.Stream.decode_many!("truefoo") end
      assert_raise UnexpectedEndOfBufferError, fn -> ExJSON.Stream.decode_many!(~S({"a":)) end
    end
  end

  describe "ExJSON.Stream.decode/2 and decode!/2 across arbitrary chunk boundaries" do
    test "decodes 1-byte-at-a-time chunks across strings, escapes, UTF-8, numbers, and containers" do
      payload =
        [
          ~S({"id":1,"text":"héllo \"world\" \\ \uD83D\uDE0D 🌍","nested":{"arr":[1,2.5,-0.25,1.5e-2]}}),
          ~S([true,false,null,"bracket } ] inside string"]),
          ~S("standalone string with \"quote\""),
          "0",
          "-42",
          "3.14159",
          "true",
          "false",
          "null"
        ]
        |> Enum.join("\n")

      expected = [
        %{
          "id" => 1,
          "text" => "héllo \"world\" \\ 😍 🌍",
          "nested" => %{"arr" => [1, 2.5, -0.25, 0.015]}
        },
        [true, false, nil, "bracket } ] inside string"],
        "standalone string with \"quote\"",
        0,
        -42,
        3.14159,
        true,
        false,
        nil
      ]

      # Feed 1 byte per chunk (with intermittent empty chunks)
      one_byte_chunks =
        for <<b <- payload>> do
          <<b>>
        end
        |> Enum.intersperse("")

      assert one_byte_chunks |> ExJSON.Stream.decode!() |> Enum.to_list() == expected

      assert one_byte_chunks |> ExJSON.Stream.decode() |> Enum.to_list() ==
               Enum.map(expected, &{:ok, &1})

      # Also test iodata chunks
      iodata_chunks = [["{", ?"], "k\":", [?1, ?}], "\n[2,3]"]

      assert iodata_chunks |> ExJSON.Stream.decode!() |> Enum.to_list() == [
               %{"k" => 1},
               [2, 3]
             ]
    end

    test "applies decode/2 options including keys, strings, ordered_objects, decimals, duplicate_keys, and max_depth" do
      ndjson = ~S({"b":1,"a":1.5,"b":2}) <> "\n" <> ~S({"x":[1,2]}) <> "\n"

      assert [ndjson]
             |> ExJSON.Stream.decode!(keys: :atoms, floats: :decimals, duplicate_keys: :first)
             |> Enum.to_list() == [
               %{b: 1, a: Decimal.new("1.5")},
               %{x: [1, 2]}
             ]

      assert [ndjson]
             |> ExJSON.Stream.decode!(objects: :ordered_objects)
             |> Enum.take(1) == [
               OrderedObject.new([{"b", 1}, {"a", 1.5}, {"b", 2}])
             ]

      assert [ndjson] |> ExJSON.Stream.decode(duplicate_keys: :error) |> Enum.to_list() == [
               {:error, {:duplicate_key, "b"}}
             ]

      assert_raise DecoderError, ~r/duplicate key "b"/, fn ->
        [ndjson] |> ExJSON.Stream.decode!(duplicate_keys: :error) |> Enum.to_list()
      end
    end

    test "enforces max_depth incrementally on unbounded adversarial streams without buffering" do
      infinite_open = Stream.repeatedly(fn -> "[" end)

      assert infinite_open
             |> ExJSON.Stream.decode(max_depth: 5)
             |> Enum.to_list() == [{:error, {:max_depth_exceeded, 5}}]

      err =
        assert_raise DecoderError, ~r/maximum nesting depth 5 exceeded/, fn ->
          infinite_open |> ExJSON.Stream.decode!(max_depth: 5) |> Enum.to_list()
        end

      assert err.reason == {:max_depth_exceeded, 5}
    end

    test "yields valid preceding elements lazily before surfacing an error on later elements" do
      chunks = [~S({"ok":1}) <> "\nbad"]

      assert chunks |> ExJSON.Stream.decode() |> Enum.take(1) == [{:ok, %{"ok" => 1}}]
      assert chunks |> ExJSON.Stream.decode!() |> Enum.take(1) == [%{"ok" => 1}]

      assert [{:ok, %{"ok" => 1}}, {:error, {:unexpected_token, "bad"}}] =
               chunks |> ExJSON.Stream.decode() |> Enum.to_list()

      assert_raise UnexpectedTokenError, fn ->
        chunks |> ExJSON.Stream.decode!() |> Enum.to_list()
      end

      # Trailing truncated value after a valid value
      trunc_chunks = [~S({"ok":1}) <> "\n" <> ~S({"incomplete":)]

      assert [{:ok, %{"ok" => 1}}, {:error, :unexpected_end_of_buffer}] =
               trunc_chunks |> ExJSON.Stream.decode() |> Enum.to_list()

      assert_raise UnexpectedEndOfBufferError, fn ->
        trunc_chunks |> ExJSON.Stream.decode!() |> Enum.to_list()
      end

      # Error on chunk 1 followed by more chunks halts cleanly
      multi = ["bad", ~S({"never":1})]

      assert [{:error, {:unexpected_token, "bad"}}] =
               multi |> ExJSON.Stream.decode() |> Enum.to_list()

      # Unseparated literal across chunks fails cleanly without emitting false positive
      assert ["true", "foo"] |> ExJSON.Stream.decode() |> Enum.to_list() == [
               {:error, {:unexpected_token, "foo"}}
             ]

      assert ["123", "abc"] |> ExJSON.Stream.decode() |> Enum.to_list() == [
               {:error, {:unexpected_token, "abc"}}
             ]

      assert ["tr"] |> ExJSON.Stream.decode() |> Enum.to_list() == [
               {:error, {:unexpected_token, "tr"}}
             ]

      assert ["tx"] |> ExJSON.Stream.decode() |> Enum.to_list() == [
               {:error, {:unexpected_token, "tx"}}
             ]
    end

    test "validates decode options eagerly when building streams" do
      assert_raise ArgumentError, fn -> ExJSON.Stream.decode([], max_depth: 0) end
      assert_raise ArgumentError, fn -> ExJSON.Stream.decode!([], duplicate_keys: :bogus) end
      assert_raise ArgumentError, fn -> ExJSON.Stream.decode_many("", keys: :bogus) end
      assert_raise ArgumentError, fn -> ExJSON.Stream.decode_many!("", unknown: true) end
    end
  end
end
