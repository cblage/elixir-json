defmodule ExJSON.DecodeOptionsTest do
  use ExUnit.Case, async: true

  describe "decode/2 and decode!/2 :keys option" do
    test "routes default options cleanly and converts keys with :atoms, :atoms!, and functions" do
      json =
        ~S({"a":1,"nested":{"b":[true,false,null,-0.5,-42,0,-0,42,"hi"]},"empty":{},"arr":[]})

      assert ExJSON.decode(json, []) == ExJSON.decode(json)
      assert ExJSON.decode(json, keys: :strings, strings: :reference) == ExJSON.decode(json)
      assert ExJSON.decode!(json, keys: :strings, strings: :reference) == ExJSON.decode!(json)

      expected_atoms = %{
        a: 1,
        nested: %{b: [true, false, nil, -0.5, -42, 0, 0, 42, "hi"]},
        empty: %{},
        arr: []
      }

      assert {:ok, ^expected_atoms} = ExJSON.decode(json, keys: :atoms)
      assert ExJSON.decode!(json, keys: :atoms) == expected_atoms
      assert ExJSON.decode!(json, keys: :atoms) == Jason.decode!(json, keys: :atoms)

      assert {:ok, ^expected_atoms} = ExJSON.decode(json, keys: :atoms!)
      assert ExJSON.decode!(json, keys: :atoms!) == expected_atoms

      unknown = "ex_json_nonexistent_atom_#{System.unique_integer([:positive])}"

      assert_raise ArgumentError, fn ->
        ExJSON.decode("{\"#{unknown}\":1}", keys: :atoms!)
      end

      assert_raise ArgumentError, fn ->
        ExJSON.decode!("{\"#{unknown}\":1}", keys: :atoms!)
      end

      assert {:ok, %{"A" => 1, "B" => %{"C" => 2}}} =
               ExJSON.decode(~S({"a":1,"b":{"c":2}}), keys: &String.upcase/1)

      assert ExJSON.decode!(~S({"a":1,"A":2}), keys: &String.downcase/1) == %{"a" => 2}
      assert ExJSON.decode!(~S({"A":1,"a":2}), keys: &String.downcase/1) == %{"a" => 2}
      assert ExJSON.decode!(~S({"\u0061":1}), keys: :atoms) == %{a: 1}
    end

    test "decodes 500 levels of alternating nested containers under non-default options" do
      nested =
        Enum.reduce(1..500, "leaf", fn idx, acc ->
          if rem(idx, 2) == 0, do: %{n: acc}, else: [acc]
        end)

      encoded = ExJSON.encode!(nested)
      assert ExJSON.decode!(encoded, keys: :atoms!, strings: :copy) == nested
    end
  end

  describe "decode/2 and decode!/2 :strings option" do
    test "copies decoded keys and values with strings: :copy so large source binaries are not retained" do
      long_key = String.duplicate("k", 80)
      long_val = String.duplicate("v", 100)
      nested_val = String.duplicate("n", 90)
      pad = String.duplicate("x", 10_000)

      big_json =
        ~s({"#{long_key}":"#{long_val}","nested":["#{nested_val}"],"pad":"#{pad}"})

      ref_decoded = ExJSON.decode!(big_json, strings: :reference)
      assert :binary.referenced_byte_size(ref_decoded[long_key]) >= 10_000

      copied = ExJSON.decode!(big_json, strings: :copy)
      assert copied == ref_decoded
      assert :binary.referenced_byte_size(copied[long_key]) == byte_size(long_val)
      assert :binary.referenced_byte_size(hd(copied["nested"])) == byte_size(nested_val)

      for key <- Map.keys(copied) do
        assert :binary.referenced_byte_size(key) ==
                 :binary.referenced_byte_size(:binary.copy(key))

        assert :binary.referenced_byte_size(key) < byte_size(big_json)

        if byte_size(key) > 64 do
          assert :binary.referenced_byte_size(key) == byte_size(key)
        end
      end

      custom_copied = ExJSON.decode!(big_json, keys: & &1, strings: :copy)

      for key <- Map.keys(custom_copied) do
        assert :binary.referenced_byte_size(key) ==
                 :binary.referenced_byte_size(:binary.copy(key))

        assert :binary.referenced_byte_size(key) < byte_size(big_json)

        if byte_size(key) > 64 do
          assert :binary.referenced_byte_size(key) == byte_size(key)
        end
      end

      keys_only_copied = ExJSON.decode!(big_json, keys: :copy)
      assert keys_only_copied == ref_decoded

      for key <- Map.keys(keys_only_copied) do
        assert :binary.referenced_byte_size(key) ==
                 :binary.referenced_byte_size(:binary.copy(key))

        assert :binary.referenced_byte_size(key) < byte_size(big_json)

        if byte_size(key) > 64 do
          assert :binary.referenced_byte_size(key) == byte_size(key)
        end
      end

      assert :binary.referenced_byte_size(keys_only_copied[long_key]) >= 10_000
    end

    test "handles SWAR string boundaries, pretty whitespace, UTF-8 keys/values, and Clinger floats" do
      pretty = """
      {
          "short": "ok",
          "long_key_past_seven": "long_value_past_seven_bytes_here",
          "escaped_key\\n1": "line1\\nline2",
          "café_key": "héllo 🌍",
          "nums": [0, 0.5, 0e1, 123, 1e2, 900719925474099.5, 9007199254740992.5, 12345678901234567890, -0, -42, -1.5],
          "dup": 1,
          "dup": 2,
          "empty_ws": {   },
          "empty_arr_ws": [   ]
      }
      """

      expected = ExJSON.decode!(pretty)
      assert ExJSON.decode!(pretty, keys: :copy) == expected
      assert ExJSON.decode!(pretty, strings: :copy) == expected
      assert ExJSON.decode!(pretty, keys: &String.upcase/1)["DUP"] == 2
      assert ExJSON.decode!(pretty, floats: :native) == expected

      esc_json = ~S({
        "url": "https:\/\/media0.giphy.com\/media\/abc\/giphy.gif",
        "all": "a\/b\nc\"d\\e\tf\rg\bh\fi",
        "five": "1\n2\n3\n4\n5\n6",
        "esc_u": "a\/b\u00e9",
        "esc_utf8": "a\/b café",
        "arr2": [1, 2],
        "arr3": [1, 2, 3],
        "arr4": [1, 2, 3, 4]
      })

      esc_expected = ExJSON.decode!(esc_json)
      assert ExJSON.decode!(esc_json, keys: :copy) == esc_expected
      assert ExJSON.decode!(esc_json, strings: :copy) == esc_expected
      assert ExJSON.decode!(esc_json, keys: :atoms) == Jason.decode!(esc_json, keys: :atoms)

      dec_json =
        ~S([0, -0, 0.0, -0.0, -0.5, -42, -12345678901234567890, -12345678901234567890.5, 123456789012345678.5, 0e2, -0e2, 1e2, 1.5e-2, 1.5e+2])

      assert ExJSON.decode!(dec_json, floats: :decimals) == [
               0,
               0,
               Decimal.new("0.0"),
               Decimal.new("-0.0"),
               Decimal.new("-0.5"),
               -42,
               -12_345_678_901_234_567_890,
               Decimal.new("-12345678901234567890.5"),
               Decimal.new("123456789012345678.5"),
               Decimal.new("0e2"),
               Decimal.new("-0e2"),
               Decimal.new("1e2"),
               Decimal.new("1.5e-2"),
               Decimal.new("1.5e+2")
             ]

      for bad_dec <- ["1e", "1e+", "1ex", "-0e", "-0e-", "-1e+x"] do
        assert {:error, _} = ExJSON.decode(bad_dec, floats: :decimals)
      end

      assert {:error, :unexpected_end_of_buffer} = ExJSON.decode("\"a\\nb", strings: :copy)

      assert {:error, {:unexpected_token, _}} =
               ExJSON.decode(<<"\"a\\n", 0x01, "\"">>, strings: :copy)

      assert {:error, {:unexpected_token, _}} =
               ExJSON.decode(<<"{\"", 0x01, "\":1}">>, keys: :copy)
    end
  end

  describe "decode/2 charlist, iodata, bitstring, and error parity" do
    test "handles charlists, iodata lists, malformed charlists, and non-binary bitstrings" do
      assert {:ok, %{a: 1}} = ExJSON.decode(~c"{\"a\":1}", keys: :atoms)
      assert ExJSON.decode!(~c"{\"a\":1}", keys: :atoms) == %{a: 1}
      assert {:ok, %{a: 1}} = ExJSON.decode(["{\"a\":", "1}"], keys: :atoms)

      assert {:error, {:unexpected_token, ~c"bad"}} = ExJSON.decode(~c"bad", keys: :atoms)
      assert {:error, :unexpected_end_of_buffer} = ExJSON.decode(~c"[1,", keys: :atoms)
      assert {:error, {:unexpected_token, [0xD800]}} = ExJSON.decode([0xD800], keys: :atoms)
      assert {:error, {:unexpected_token, [?a | ?b]}} = ExJSON.decode([?a | ?b], keys: :atoms)
      assert {:error, {:unexpected_token, <<1::1>>}} = ExJSON.decode(<<1::1>>, keys: :atoms)
    end

    test "matches default decode/1 errors across EOF, delimiter, number, and string failures" do
      bad_inputs = [
        "",
        "   ",
        "1 trailing",
        "-hello",
        "{",
        "{\"a\"",
        "{\"a\" 1}",
        "{\"a\":",
        "{\"a\":}",
        "{\"a\":1",
        "{\"a\":1,",
        "{\"a\":1 2}",
        "{1:2}",
        "[",
        "[1",
        "[1,",
        "[1,]",
        "[1 2]",
        <<"\"bad", 0x01, "\"">>,
        <<"\"bad", 0xFF, "\"">>
      ]

      for input <- bad_inputs do
        expected = ExJSON.decode(input)
        assert {:error, reason} = expected
        assert ExJSON.decode(input, keys: :atoms) == expected
        assert ExJSON.decode(input, strings: :copy) == expected

        case reason do
          :unexpected_end_of_buffer ->
            assert_raise ExJSON.Decoder.UnexpectedEndOfBufferError, fn ->
              ExJSON.decode!(input, keys: :atoms)
            end

          {:unexpected_token, _} ->
            assert_raise ExJSON.Decoder.UnexpectedTokenError, fn ->
              ExJSON.decode!(input, keys: :atoms)
            end
        end
      end
    end
  end

  describe "decode/2 :duplicate_keys and :max_depth guards" do
    test "handles duplicate_keys :last, :first, and :error across maps, OrderedObject, and key transforms" do
      dup_json = ~S({"a":1,"b":2,"a":3,"nested":{"x":10,"x":20}})

      assert ExJSON.decode!(dup_json, duplicate_keys: :last) == %{
               "a" => 3,
               "b" => 2,
               "nested" => %{"x" => 20}
             }

      assert ExJSON.decode!(dup_json, duplicate_keys: :first) == %{
               "a" => 1,
               "b" => 2,
               "nested" => %{"x" => 10}
             }

      assert ExJSON.decode!(dup_json, duplicate_keys: :first) == Jason.decode!(dup_json)

      assert {:error, {:duplicate_key, "a"}} =
               ExJSON.decode(~S({"a":1,"b":2,"a":3}), duplicate_keys: :error)

      assert {:error, {:duplicate_key, "x"}} = ExJSON.decode(dup_json, duplicate_keys: :error)

      err =
        assert_raise ExJSON.Decoder.Error, ~r/duplicate key "a"/, fn ->
          ExJSON.decode!(~S({"a":1,"b":2,"a":3}), duplicate_keys: :error)
        end

      assert err.reason == {:duplicate_key, "a"}

      # Escaped key colliding with plain key
      assert {:error, {:duplicate_key, "a"}} =
               ExJSON.decode(~S({"a":1,"\u0061":2}), duplicate_keys: :error)

      # Key transform introducing a collision
      assert {:error, {:duplicate_key, "k"}} =
               ExJSON.decode(~S({"K":1,"k":2}),
                 keys: &String.downcase/1,
                 duplicate_keys: :error
               )

      assert ExJSON.decode!(~S({"a":1,"b":2}), duplicate_keys: :error) == %{"a" => 1, "b" => 2}

      # OrderedObject behavior with duplicate_keys
      assert ExJSON.decode!(dup_json, objects: :ordered_objects, duplicate_keys: :first) ==
               ExJSON.OrderedObject.new([
                 {"a", 1},
                 {"b", 2},
                 {"nested", ExJSON.OrderedObject.new([{"x", 10}])}
               ])

      assert {:error, {:duplicate_key, "a"}} =
               ExJSON.decode(~S({"a":1,"b":2,"a":3}),
                 objects: :ordered_objects,
                 duplicate_keys: :error
               )

      assert ExJSON.decode!(~S({"a":1,"b":2}),
               objects: :ordered_objects,
               duplicate_keys: :error
             ) == ExJSON.OrderedObject.new([{"a", 1}, {"b", 2}])

      # Charlist input preserves duplicate_keys error
      assert {:error, {:duplicate_key, "a"}} =
               ExJSON.decode(~c"{\"a\":1,\"a\":2}", duplicate_keys: :error)
    end

    test "enforces O(1) max_depth across nested objects, arrays, siblings, and escaped strings" do
      # Scalars have depth 0
      for scalar <- ["42", ~S("hi"), "true", "false", "null"] do
        assert {:ok, _} = ExJSON.decode(scalar, max_depth: 1)
      end

      # Depth 1 containers succeed at max_depth: 1
      for depth1 <- ["{}", "[]", ~S({"a":1,"b":"x\/y"}), ~S([1,"a",true])] do
        assert {:ok, _} = ExJSON.decode(depth1, max_depth: 1)
      end

      # Depth 2 containers fail at max_depth: 1
      for depth2 <- [~S({"a":{}}), "[[]]", "[{}]", ~S({"a":[]})] do
        assert {:error, {:max_depth_exceeded, 1}} = ExJSON.decode(depth2, max_depth: 1)

        err =
          assert_raise ExJSON.Decoder.Error, ~r/maximum nesting depth 1 exceeded/, fn ->
            ExJSON.decode!(depth2, max_depth: 1)
          end

        assert err.reason == {:max_depth_exceeded, 1}
      end

      # Sibling containers decrement depth cleanly on close (including escaped-string final values)
      siblings = ~S([{"a":"x\/y"},{"b":"z\/w"},[1,2],{},[]])
      assert {:ok, decoded} = ExJSON.decode(siblings, max_depth: 2)
      assert length(decoded) == 5
      assert {:error, {:max_depth_exceeded, 1}} = ExJSON.decode(siblings, max_depth: 1)

      assert {:error, {:max_depth_exceeded, 2}} = ExJSON.decode(~S([{"a":[1]}]), max_depth: 2)
      assert ExJSON.decode!(~S([{"a":[1]}]), max_depth: 3) == [%{"a" => [1]}]

      # Deep nesting boundary
      deep = String.duplicate("[", 200) <> "1" <> String.duplicate("]", 200)
      assert {:ok, _} = ExJSON.decode(deep, max_depth: 200)
      assert {:error, {:max_depth_exceeded, 199}} = ExJSON.decode(deep, max_depth: 199)
      assert {:ok, _} = ExJSON.decode(deep, max_depth: :infinity)
    end

    test "decodes escaped strings inside nested arrays and malformed array closes under options" do
      for opts <- [
            [strings: :copy],
            [keys: :copy],
            [objects: :ordered_objects],
            [max_depth: 10]
          ] do
        assert {:ok, decoded} = ExJSON.decode(~S({"a":["\n","x"]}), opts)
        expected = ExJSON.decode!(~S({"a":["\n","x"]}), opts)
        assert decoded == expected

        if opts == [objects: :ordered_objects] do
          assert decoded == ExJSON.OrderedObject.new([{"a", ["\n", "x"]}])
        else
          assert decoded == %{"a" => ["\n", "x"]}
        end

        assert {:ok, _} = ExJSON.decode(~S({"a":["\n","x","y\tz"],"b":[["a\/b","c"]]}), opts)

        assert {:error, {:unexpected_token, "}"}} =
                 ExJSON.decode(~S({"a":["\n"}), opts)
      end
    end

    test "preserves full tail on strings with 2^27 literal bytes after an escape under options" do
      literal_len = 0x8000000
      payload = <<?", ?\\, ?n, :binary.copy("a", literal_len)::binary, ?z, ?">>

      decoded = ExJSON.decode!(payload, keys: :copy)
      assert byte_size(decoded) == literal_len + 2
      assert binary_part(decoded, 0, 2) == "\na"
      assert binary_part(decoded, literal_len + 1, 1) == "z"
      :erlang.garbage_collect()
    end
  end

  describe "decode/2 option validation" do
    test "raises ArgumentError on unknown or invalid options" do
      for opts <- [
            [keys: :bogus],
            [keys: 123],
            [keys: fn a, b -> {a, b} end],
            [strings: :bogus],
            [duplicate_keys: :bogus],
            [max_depth: 0],
            [max_depth: -5],
            [max_depth: :bogus],
            [unknown: true],
            [:atoms],
            :not_a_list
          ] do
        assert_raise ArgumentError, fn -> ExJSON.decode("{}", opts) end
        assert_raise ArgumentError, fn -> ExJSON.decode!("{}", opts) end
      end
    end
  end
end
