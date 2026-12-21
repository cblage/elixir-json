defmodule ExJSON.EncoderProtocolAndEdgeCasesTest do
  use ExUnit.Case, async: true

  alias ExJSON.Encoder
  alias ExJSON.Encoder.Helpers
  alias ExJSON.EncoderTestSupport.CustomError
  alias ExJSON.EncoderTestSupport.CustomInvalidUtf8
  alias ExJSON.EncoderTestSupport.CustomUnexpected
  alias ExJSON.EncoderTestSupport.CustomValid
  alias ExJSON.EncoderTestSupport.PlainStruct
  alias ExJSON.TestSupport.ReferenceJSON

  describe "ExJSON.Encoder protocol typeof/1 and direct encode/1" do
    test "returns JSON type atoms for all built-in and fallback types" do
      assert Encoder.typeof({1, 2}) == :array
      assert Encoder.typeof([]) == :array
      assert Encoder.typeof([1, 2]) == :array
      assert Encoder.typeof(a: 1) == :object
      assert Encoder.typeof(42) == :number
      assert Encoder.typeof(3.14) == :number
      assert Encoder.typeof(true) == :boolean
      assert Encoder.typeof(false) == :boolean
      assert Encoder.typeof(nil) == :null
      assert Encoder.typeof(:symbol) == :string
      assert Encoder.typeof("hello") == :string
      assert Encoder.typeof(<<1::1>>) == :string
      assert Encoder.typeof(%{a: 1}) == :object
      assert Encoder.typeof(%PlainStruct{}) == :object
      assert Encoder.typeof(%CustomValid{}) == :object
      assert Encoder.typeof(%CustomInvalidUtf8{}) == :string
      assert Encoder.typeof(%CustomError{}) == :object
      assert Encoder.typeof(%CustomUnexpected{}) == :object
      assert Encoder.typeof(self()) == :string
      assert Encoder.typeof(make_ref()) == :string
    end

    test "dispatches direct ExJSON.Encoder.encode/1 calls" do
      assert {:ok, "[]"} = Encoder.encode([])
      assert {:ok, "[1,2]"} = Encoder.encode([1, 2])
      assert {:ok, "{\"a\":1}"} = Encoder.encode(a: 1)
      assert {:ok, "[1,2]"} = Encoder.encode({1, 2})
      assert {:ok, "42"} = Encoder.encode(42)
      assert {:ok, "3.14"} = Encoder.encode(3.14)
      assert {:ok, "null"} = Encoder.encode(nil)
      assert {:ok, "true"} = Encoder.encode(true)
      assert {:ok, "false"} = Encoder.encode(false)
      assert {:ok, "\"sym\""} = Encoder.encode(:sym)
      assert {:ok, "\"str\""} = Encoder.encode("str")
      assert {:error, :invalid_bitstring} = Encoder.encode(<<1::1>>)
      assert {:ok, "{\"a\":1}"} = Encoder.encode(%{a: 1})

      assert_raise Protocol.UndefinedError, fn ->
        Encoder.encode(%PlainStruct{name: "alpha", count: 3})
      end

      assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
               ExJSON.encode(%PlainStruct{name: "alpha", count: 3})

      assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
               ExJSON.encode_to_iodata(%PlainStruct{name: "alpha", count: 3})

      assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
               Helpers.enum_encode([%PlainStruct{}])

      assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
               Helpers.dict_encode(%{a: %PlainStruct{}})

      assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
               Helpers.dict_encode([{:a, %PlainStruct{}}])

      for non_json <- [self(), make_ref(), fn -> :ok end] do
        assert_raise Protocol.UndefinedError, fn ->
          Encoder.encode(non_json)
        end

        assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
                 ExJSON.encode(non_json)

        assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
                 ExJSON.encode_to_iodata(non_json)

        assert_raise Protocol.UndefinedError, fn -> ExJSON.encode!(non_json) end
        assert_raise Protocol.UndefinedError, fn -> ExJSON.encode_to_iodata!(non_json) end

        assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
                 Helpers.enum_encode([non_json])

        assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
                 Helpers.dict_encode(%{a: non_json})
      end
    end
  end

  describe "ExJSON.Encoder.Helpers.enum_encode/1 and dict_encode/1" do
    test "encodes lists, ranges, sets, streams, and propagates errors in enum_encode/1" do
      assert {:ok, "[]"} = Helpers.enum_encode([])
      assert {:ok, "[1,\"a\",true]"} = Helpers.enum_encode([1, "a", true])
      assert {:ok, "[1,2,3]"} = Helpers.enum_encode(1..3)
      assert {:ok, "[7]"} = Helpers.enum_encode(MapSet.new([7]))
      assert {:ok, "[10,20]"} = Helpers.enum_encode(Stream.take([10, 20, 30], 2))
      assert {:error, :invalid_utf8} = Helpers.enum_encode([<<0xFF>>])
    end

    test "encodes maps, pair lists, sets, and propagates errors in dict_encode/1" do
      assert {:ok, "{}"} = Helpers.dict_encode(%{})
      assert {:ok, "{\"a\":1}"} = Helpers.dict_encode(%{a: 1})
      assert {:error, :invalid_utf8} = Helpers.dict_encode(%{a: <<0xFF>>})
      assert {:ok, "{}"} = Helpers.dict_encode([])
      assert {:ok, "{\"only\":42}"} = Helpers.dict_encode(MapSet.new([{:only, 42}]))
      assert {:error, :invalid_utf8} = Helpers.dict_encode([{:bad, <<0xFF>>}])

      {:ok, pairs_json} =
        Helpers.dict_encode([{"str_key", 1}, {:atom_key, "v"}, {2, "int"}, {true, "b"}, {nil, 0}])

      assert pairs_json ==
               "{\"str_key\":1,\"atom_key\":\"v\",\"2\":\"int\",\"true\":\"b\",\"nil\":0}"
    end
  end

  describe "custom ExJSON.Encoder protocol handling" do
    test "encodes custom valid structs at top-level and nested" do
      term = %CustomValid{value: 123}
      assert {:ok, "{\"custom\":123}"} = ExJSON.encode(term)
      assert ExJSON.encode!(term) == "{\"custom\":123}"
      assert {:ok, io} = ExJSON.encode_to_iodata(term)
      assert IO.iodata_to_binary(io) == "{\"custom\":123}"
      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(term)) == "{\"custom\":123}"

      nested = %{"items" => [term, {term}]}

      assert ExJSON.decode!(ExJSON.encode!(nested)) == %{
               "items" => [%{"custom" => 123}, [%{"custom" => 123}]]
             }
    end

    test "rejects invalid UTF-8, error tuples, and non-tuple returns from custom encoders" do
      cases = [
        {%CustomInvalidUtf8{}, :invalid_utf8},
        {%CustomError{reason: :boom}, :boom},
        {%CustomUnexpected{return_value: :weird}, :weird}
      ]

      for {term, expected_reason} <- cases do
        assert {:error, ^expected_reason} = ExJSON.encode(term)
        assert {:error, ^expected_reason} = ExJSON.encode_to_iodata(term)
        assert {:error, ^expected_reason} = ExJSON.encode([term])
        assert {:error, ^expected_reason} = ExJSON.encode(%{"k" => term})

        err1 = assert_raise ExJSON.Encoder.Error, fn -> ExJSON.encode!(term) end
        assert err1.error_info == expected_reason

        err2 = assert_raise ExJSON.Encoder.Error, fn -> ExJSON.encode_to_iodata!(term) end
        assert err2.error_info == expected_reason
      end
    end
  end

  describe "encoder fast-path and SWAR boundary edge cases" do
    test "encodes float-head lists, mixed non-keyword lists, and non-string-key maps" do
      for term <- [
            [1.5, 2.5, -0.25],
            [-0.0, 1.0e20],
            [{:a, 1}, "not_a_pair"],
            [{:a, 1}, {"b", 2}]
          ] do
        encoded = ExJSON.encode!(term)
        assert {:ok, ^encoded} = ExJSON.encode(term)
        assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(term)) == encoded
        assert {:ok, io} = ExJSON.encode_to_iodata(term)
        assert IO.iodata_to_binary(io) == encoded
      end

      assert ExJSON.encode!([1.5, 2.5]) == "[1.5,2.5]"
      assert ExJSON.encode!([{:a, 1}, "x"]) == "[[\"a\",1],\"x\"]"

      assert ExJSON.encode!(:null) == "\"null\""
      assert ExJSON.encode!(:"a\"b\nc") == "\"a\\\"b\\nc\""
      assert ExJSON.encode!(:café) == "\"café\""

      assert ExJSON.decode!(ExJSON.encode!([{:"a\"b", 1}, {:"c\nd", 2}])) == %{
               "a\"b" => 1,
               "c\nd" => 2
             }

      assert ExJSON.decode!(ExJSON.encode!(a: 1, a: 2)) == %{"a" => 2}

      non_str_map = %{1 => "a", 2 => "b"}
      assert ExJSON.decode!(ExJSON.encode!(non_str_map)) == %{"1" => "a", "2" => "b"}

      mixed_map = %{1 => "a", "b" => 2, :c => 3, "d" => true, "e" => false, "f" => nil, "g" => ""}

      assert ExJSON.decode!(ExJSON.encode!(mixed_map)) == %{
               "1" => "a",
               "b" => 2,
               "c" => 3,
               "d" => true,
               "e" => false,
               "f" => nil,
               "g" => ""
             }

      other_keys_map = %{:a => 1, :b => 2, 1000 => 3, 1.5 => 4, "s" => 5}

      assert ExJSON.decode!(ExJSON.encode!(other_keys_map)) == %{
               "a" => 1,
               "b" => 2,
               "1000" => 3,
               "1.5" => 4,
               "s" => 5
             }

      single_maps = [
        %{"s" => ""},
        %{"s" => "hi"},
        %{"i" => 42},
        %{"big" => 1000},
        %{"f" => 1.5},
        %{"n" => nil},
        %{"t" => true},
        %{"fl" => false},
        %{"arr" => [1, 2]},
        %{a: 1},
        %{a: "hi"}
      ]

      for m <- single_maps do
        assert ExJSON.decode!(ExJSON.encode!(m)) ==
                 Map.new(m, fn {k, v} -> {to_string(k), v} end)
      end

      bool_key_map = %{true => 1, false => 2, nil => 3}
      {:ok, bool_encoded} = ExJSON.encode(bool_key_map)
      assert ExJSON.decode!(bool_encoded) == %{"true" => 1, "false" => 2, "nil" => 3}
    end

    test "matches stdlib JSON for escapable characters at every SWAR chunk offset" do
      triggers = ["\"", "\\", "\n", "\r", "\t", "\b", "\f", <<0x00>>, <<0x1F>>, "é"]

      for len <- [7, 14, 28, 42, 48, 55, 64, 72], offset <- 0..(len - 1) do
        trigger = Enum.at(triggers, rem(len + offset, length(triggers)))
        str = String.duplicate("a", offset) <> trigger <> String.duplicate("b", len - 1 - offset)

        expected = ReferenceJSON.encode!(str)
        assert ExJSON.encode!(str) == expected
        assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(str)) == expected
        assert ExJSON.decode!(expected) == str
      end
    end

    test "escapes all control bytes 0x00..0x1F in short and long (>= 64 byte tail) strings" do
      long_tail = String.duplicate("x", 80)

      for byte <- 0x00..0x1F do
        for s <- [<<byte>>, <<byte, byte>>, "pre" <> <<byte>> <> long_tail] do
          expected = ReferenceJSON.encode!(s)
          assert ExJSON.encode!(s) == expected
          assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(s)) == expected
          assert ExJSON.decode!(expected) == s
        end
      end

      double_nl = "a\n\nb\n\n\nc" <> long_tail
      assert ExJSON.encode!(double_nl) == ReferenceJSON.encode!(double_nl)
      assert ExJSON.decode!(ExJSON.encode!(double_nl)) == double_nl
    end

    test "rejects invalid UTF-8 and non-binary bitstrings across containers" do
      bad_terms = [
        <<0xFF>>,
        <<0xC3>>,
        <<0xED, 0xA0, 0x80>>,
        <<1::1>>,
        [<<0xFF>>],
        {<<0xFF>>},
        %{"k" => <<0xFF>>},
        %{<<0xFF>> => "v"},
        [a: <<0xFF>>]
      ]

      for term <- bad_terms do
        assert {:error, reason} = ExJSON.encode(term)
        assert reason in [:invalid_utf8, :invalid_bitstring]
        assert {:error, ^reason} = ExJSON.encode_to_iodata(term)
        assert_raise ExJSON.Encoder.Error, fn -> ExJSON.encode!(term) end
        assert_raise ExJSON.Encoder.Error, fn -> ExJSON.encode_to_iodata!(term) end
      end
    end
  end

  describe "exception formatting" do
    test "formats all Decoder and Encoder exception message clauses" do
      assert Exception.message(%ExJSON.Decoder.Error{}) == "Invalid JSON - unknown error"

      assert Exception.message(%ExJSON.Decoder.UnexpectedEndOfBufferError{}) ==
               "Invalid JSON - unexpected end of buffer"

      assert Exception.message(%ExJSON.Decoder.UnexpectedTokenError{token: "oops"}) ==
               "Invalid JSON - unexpected token >>oops<<"

      assert Exception.message(%ExJSON.Decoder.UnexpectedTokenError{token: <<0xFF>>}) ==
               "Invalid JSON - unexpected token >><<255>><<"

      assert Exception.message(%ExJSON.Decoder.UnexpectedTokenError{token: ~c"bad"}) ==
               "Invalid JSON - unexpected token >>bad<<"

      assert Exception.message(%ExJSON.Decoder.UnexpectedTokenError{token: [0xD800]}) ==
               "Invalid JSON - unexpected token >>[55296]<<"

      assert Exception.message(%ExJSON.Decoder.UnexpectedTokenError{token: [?a | ?b]}) ==
               "Invalid JSON - unexpected token >>[97 | 98]<<"

      assert Exception.message(%ExJSON.Decoder.UnexpectedTokenError{token: :bad_tok}) ==
               "Invalid JSON - unexpected token >>bad_tok<<"

      assert Exception.message(%ExJSON.Decoder.UnexpectedTokenError{token: 42}) ==
               "Invalid JSON - unexpected token >>42<<"

      assert Exception.message(%ExJSON.Decoder.UnexpectedTokenError{token: {:a, 1}}) ==
               "Invalid JSON - unexpected token >>{:a, 1}<<"

      assert Exception.message(%ExJSON.Encoder.Error{error_info: nil}) ==
               "An error occurred while encoding the JSON object"

      assert Exception.message(%ExJSON.Encoder.Error{error_info: :invalid_utf8}) ==
               "An error occurred while encoding the JSON object >>invalid_utf8<<"

      assert Exception.message(%ExJSON.Encoder.Error{error_info: 99}) ==
               "An error occurred while encoding the JSON object >>99<<"

      assert Exception.message(%ExJSON.Encoder.Error{error_info: "bad payload"}) ==
               "An error occurred while encoding the JSON object >>bad payload<<"

      assert Exception.message(%ExJSON.Encoder.Error{error_info: <<0xFF, 0xFE>>}) ==
               "An error occurred while encoding the JSON object >><<255, 254>><<"

      assert Exception.message(%ExJSON.Encoder.Error{error_info: {:bad, 1}}) ==
               "An error occurred while encoding the JSON object >>{:bad, 1}<<"
    end
  end
end
