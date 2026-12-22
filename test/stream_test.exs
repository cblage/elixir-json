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

    test "enforces exact max_buffer_size across containers, strings, numbers, literals, and large chunks" do
      # Exact boundary succeeds for containers, strings, numbers, and literals
      assert [~S({"a":1})] |> ExJSON.Stream.decode!(max_buffer_size: 7) |> Enum.to_list() == [
               %{"a" => 1}
             ]

      assert [~S({"a":), "1}"] |> ExJSON.Stream.decode!(max_buffer_size: 7) |> Enum.to_list() == [
               %{"a" => 1}
             ]

      assert [~S("a\"")] |> ExJSON.Stream.decode!(max_buffer_size: 5) |> Enum.to_list() == [
               "a\""
             ]

      assert ["123", "\n"] |> ExJSON.Stream.decode!(max_buffer_size: 3) |> Enum.to_list() == [123]
      assert ["7"] |> ExJSON.Stream.decode!(max_buffer_size: 1) |> Enum.to_list() == [7]
      assert ["true"] |> ExJSON.Stream.decode!(max_buffer_size: 4) |> Enum.to_list() == [true]

      # Large single chunk containing many small records succeeds when each record <= max_buffer_size
      many_lines = String.duplicate(~S({"a":1}) <> "\n", 200)

      assert [many_lines]
             |> ExJSON.Stream.decode!(max_buffer_size: 16)
             |> Enum.to_list()
             |> length() == 200

      # Exact 1-byte over-limit fails immediately
      assert [~S({"a":1})] |> ExJSON.Stream.decode(max_buffer_size: 6) |> Enum.to_list() == [
               {:error, {:max_buffer_size_exceeded, 6}}
             ]

      assert [~S("a\"")] |> ExJSON.Stream.decode(max_buffer_size: 4) |> Enum.to_list() == [
               {:error, {:max_buffer_size_exceeded, 4}}
             ]

      assert ["123", "4"] |> ExJSON.Stream.decode(max_buffer_size: 3) |> Enum.to_list() == [
               {:error, {:max_buffer_size_exceeded, 3}}
             ]

      assert ["true"] |> ExJSON.Stream.decode(max_buffer_size: 3) |> Enum.to_list() == [
               {:error, {:max_buffer_size_exceeded, 3}}
             ]

      assert [~S({})] |> ExJSON.Stream.decode(max_buffer_size: 1) |> Enum.to_list() == [
               {:error, {:max_buffer_size_exceeded, 1}}
             ]

      assert [~S("")] |> ExJSON.Stream.decode(max_buffer_size: 1) |> Enum.to_list() == [
               {:error, {:max_buffer_size_exceeded, 1}}
             ]

      # Unbounded adversarial string / flat array streams fail without buffering
      infinite_str = Stream.concat(["\""], Stream.repeatedly(fn -> "aaaaaaaa" end))

      assert infinite_str
             |> ExJSON.Stream.decode(max_buffer_size: 32)
             |> Enum.to_list() == [{:error, {:max_buffer_size_exceeded, 32}}]

      err =
        assert_raise DecoderError, ~r/maximum buffer size 32 exceeded/, fn ->
          infinite_str |> ExJSON.Stream.decode!(max_buffer_size: 32) |> Enum.to_list()
        end

      assert err.reason == {:max_buffer_size_exceeded, 32}

      infinite_arr = Stream.concat(["[1"], Stream.repeatedly(fn -> ",1" end))

      assert infinite_arr
             |> ExJSON.Stream.decode(max_buffer_size: 20)
             |> Enum.to_list() == [{:error, {:max_buffer_size_exceeded, 20}}]

      assert {:error, {:max_buffer_size_exceeded, 6}} =
               ExJSON.Stream.decode_many(~S({"a":1}), max_buffer_size: 6)
    end

    test "validates decode options eagerly when building streams" do
      for opts <- [
            [max_depth: 0],
            [duplicate_keys: :bogus],
            [max_buffer_size: 0],
            [max_buffer_size: :bad],
            [keys: :bogus],
            [unknown: true],
            :not_kw
          ] do
        assert_raise ArgumentError, fn -> ExJSON.Stream.decode([], opts) end
        assert_raise ArgumentError, fn -> ExJSON.Stream.decode!([], opts) end
        assert_raise ArgumentError, fn -> ExJSON.Stream.decode_many("", opts) end
        assert_raise ArgumentError, fn -> ExJSON.Stream.decode_many!("", opts) end
      end
    end
  end

  describe "ExJSON.Stream.encode/2, encode!/2, encode_to_iodata/2, and encode_to_iodata!/2" do
    test "lazily encodes terms into NDJSON binaries and iodata with encode options" do
      items = [%{b: 2, a: 1}, [1, "</script>"], 42, true]

      bins = items |> ExJSON.Stream.encode!(sort_keys: true, escape: :html_safe) |> Enum.to_list()

      assert bins == [
               ~S({"a":1,"b":2}) <> "\n",
               ~S([1,"\u003C\/script>"]) <> "\n",
               "42\n",
               "true\n"
             ]

      assert items
             |> ExJSON.Stream.encode(sort_keys: true, escape: :html_safe)
             |> Enum.to_list() == Enum.map(bins, &{:ok, &1})

      iodata_list =
        items
        |> ExJSON.Stream.encode_to_iodata!(
          sort_keys: true,
          escape: :html_safe,
          record_separator: "\r\n"
        )
        |> Enum.to_list()

      assert Enum.map(iodata_list, &IO.iodata_to_binary/1) == [
               ~S({"a":1,"b":2}) <> "\r\n",
               ~S([1,"\u003C\/script>"]) <> "\r\n",
               "42\r\n",
               "true\r\n"
             ]

      assert items
             |> ExJSON.Stream.encode_to_iodata(record_separator: [?\n])
             |> Enum.map(fn {:ok, io} -> IO.iodata_to_binary(io) end) ==
               items |> ExJSON.Stream.encode!() |> Enum.to_list()

      # Pretty + encode! round-trips cleanly through ExJSON.Stream.decode!
      roundtrip =
        items
        |> ExJSON.Stream.encode!(pretty: true)
        |> ExJSON.Stream.decode!()
        |> Enum.to_list()

      assert roundtrip == [%{"a" => 1, "b" => 2}, [1, "</script>"], 42, true]
    end

    test "surfaces encoding errors lazily and halts non-bang streams" do
      bad_utf8 = [%{ok: 1}, <<0xFF>>, %{never: 2}]

      assert [{:ok, ~S({"ok":1}) <> "\n"}, {:error, :invalid_utf8}] =
               bad_utf8 |> ExJSON.Stream.encode() |> Enum.to_list()

      assert [{:ok, _}, {:error, :invalid_utf8}] =
               bad_utf8 |> ExJSON.Stream.encode_to_iodata() |> Enum.to_list()

      assert [~S({"ok":1}) <> "\n"] = bad_utf8 |> ExJSON.Stream.encode!() |> Enum.take(1)

      assert_raise ExJSON.Encoder.Error, fn ->
        bad_utf8 |> ExJSON.Stream.encode!() |> Enum.to_list()
      end

      assert_raise ExJSON.Encoder.Error, fn ->
        bad_utf8 |> ExJSON.Stream.encode_to_iodata!() |> Enum.to_list()
      end

      bad_term = [1, self(), 2]

      assert [{:ok, "1\n"}, {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}}] =
               bad_term |> ExJSON.Stream.encode() |> Enum.to_list()

      assert_raise Protocol.UndefinedError, fn ->
        bad_term |> ExJSON.Stream.encode!() |> Enum.to_list()
      end

      # Surfaces deferred decode and encode errors without pulling another upstream item
      raising_tail = Stream.map([:never], fn _ -> raise "upstream should not be read" end)

      decode_src = Stream.concat(["{}bad"], raising_tail)

      assert [{:ok, %{}}, {:error, {:unexpected_token, "bad"}}] =
               decode_src |> ExJSON.Stream.decode() |> Enum.to_list()

      assert [{:ok, %{}}] = decode_src |> ExJSON.Stream.decode() |> Enum.take(1)

      assert [{{:ok, %{}}, 1}, {{:error, {:unexpected_token, "bad"}}, 2}] =
               decode_src |> ExJSON.Stream.decode() |> Stream.zip(1..5) |> Enum.to_list()

      assert [%{}] = decode_src |> ExJSON.Stream.decode!() |> Enum.take(1)

      assert_raise UnexpectedTokenError, fn ->
        decode_src |> ExJSON.Stream.decode!() |> Enum.to_list()
      end

      encode_src = Stream.concat([%{ok: 1}, <<0xFF>>], raising_tail)

      assert [{:ok, ~S({"ok":1}) <> "\n"}, {:error, :invalid_utf8}] =
               encode_src |> ExJSON.Stream.encode() |> Enum.to_list()

      assert [{{:ok, ~S({"ok":1}) <> "\n"}, 1}, {{:error, :invalid_utf8}, 2}] =
               encode_src |> ExJSON.Stream.encode() |> Stream.zip(1..5) |> Enum.to_list()

      assert [{:ok, _}, {:error, :invalid_utf8}] =
               encode_src |> ExJSON.Stream.encode_to_iodata() |> Enum.to_list()

      # Eager option validation
      for opts <- [
            [record_separator: 123],
            [record_separator: [:not_iodata]],
            [escape: :bogus],
            [unknown: true],
            :not_kw
          ] do
        assert_raise ArgumentError, fn -> ExJSON.Stream.encode([], opts) end
        assert_raise ArgumentError, fn -> ExJSON.Stream.encode!([], opts) end
        assert_raise ArgumentError, fn -> ExJSON.Stream.encode_to_iodata([], opts) end
        assert_raise ArgumentError, fn -> ExJSON.Stream.encode_to_iodata!([], opts) end
      end
    end
  end
end
