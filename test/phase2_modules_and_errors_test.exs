defmodule ExJSON.Phase2ModulesAndErrorsTest do
  use ExUnit.Case, async: true

  import ExJSON.Sigil
  require ExJSON.Helpers

  alias ExJSON.Decoder.UnexpectedEndOfBufferError
  alias ExJSON.Decoder.UnexpectedTokenError
  alias ExJSON.Encoder
  alias ExJSON.Fragment
  alias ExJSON.Helpers
  alias ExJSON.OrderedObject

  describe "ExJSON.Fragment" do
    test "embeds binary, iodata, and function fragments without re-encoding" do
      bin_frag = Fragment.new(~S({"cached":true}))
      io_frag = Fragment.new(["[", "1,", "2", "]"])

      fun_frag =
        Fragment.new(fn
          :default -> ~S("default_mode")
          _opts -> ~S("opts_mode")
        end)

      assert Encoder.typeof(bin_frag) == :fragment
      assert {:ok, ~S({"cached":true})} = Encoder.encode(bin_frag)
      assert {:ok, "[1,2]"} = Encoder.encode(io_frag)
      assert {:ok, ~S("default_mode")} = Encoder.encode(fun_frag)

      assert ExJSON.encode!(%{a: bin_frag}) == ~S({"a":{"cached":true}})
      assert ExJSON.encode!([bin_frag, io_frag]) == ~S([{"cached":true},[1,2]])
      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(%{a: io_frag})) == ~S({"a":[1,2]})

      assert ExJSON.encode!(%{a: bin_frag}, pretty: true) ==
               "{\n  \"a\": {\n    \"cached\": true\n  }\n}"

      assert ExJSON.encode!(fun_frag) == ~S("default_mode")
      assert ExJSON.encode!(fun_frag, escape: :html_safe) == ~S("opts_mode")

      err_frag = Fragment.new(fn _ -> throw({:ex_json_encode_error, :bad_frag}) end)
      assert {:error, :bad_frag} = Encoder.encode(err_frag)
      assert {:error, :bad_frag} = ExJSON.encode(err_frag)
    end

    test "applies contextual escape modes to static binary and iodata fragments" do
      raw =
        ~S[{"html":"</script><script>alert(1)</script>","sep":"] <>
          "\u2028\u2029" <> ~S[","u":"café 😀"}]

      bin_frag = Fragment.new(raw)
      io_frag = Fragment.new([~S[{"html":"</script>","u":"café], ~S["}]])

      # Default :json mode returns static fragments verbatim.
      assert ExJSON.encode!(%{d: bin_frag}) == "{\"d\":" <> raw <> "}"

      # :html_safe escapes /, <, U+2028, and U+2029 inside strings and is idempotent.
      html = ExJSON.encode!(%{d: bin_frag}, escape: :html_safe)
      refute String.contains?(html, "</script>")
      refute String.contains?(html, "<")
      refute String.contains?(html, "\u2028")
      refute String.contains?(html, "\u2029")
      assert ExJSON.decode!(html) == %{"d" => ExJSON.decode!(raw)}

      already_escaped = Fragment.new(ExJSON.encode!(bin_frag, escape: :html_safe))
      assert ExJSON.encode!(%{d: already_escaped}, escape: :html_safe) == html

      io_html = ExJSON.encode!(%{d: io_frag}, escape: :html_safe)
      refute String.contains?(io_html, "</script>")
      assert ExJSON.decode!(io_html) == %{"d" => %{"html" => "</script>", "u" => "café"}}

      # :javascript_safe escapes U+2028 and U+2029.
      js = ExJSON.encode!(%{d: bin_frag}, escape: :javascript_safe)
      refute String.contains?(js, "\u2028")
      refute String.contains?(js, "\u2029")
      assert ExJSON.decode!(js) == %{"d" => ExJSON.decode!(raw)}

      # :unicode_safe escapes non-ASCII code points including supplementary characters.
      uni = ExJSON.encode!(%{d: bin_frag}, escape: :unicode_safe)
      assert Enum.all?(:binary.bin_to_list(uni), &(&1 < 128))
      assert String.contains?(uni, "\\u00E9")
      assert String.contains?(uni, "\\uD83D\\uDE00")
      assert ExJSON.decode!(uni) == %{"d" => ExJSON.decode!(raw)}

      # Invalid UTF-8 in static fragments is rejected under contextual escape modes.
      bad_frag = Fragment.new(["\"", <<0xFF>>, "\""])
      assert {:error, :invalid_utf8} = ExJSON.encode(%{d: bad_frag}, escape: :html_safe)
      assert {:error, :invalid_utf8} = ExJSON.encode(%{d: bad_frag}, escape: :unicode_safe)
    end
  end

  describe "ExJSON.OrderedObject" do
    test "preserves key order across encoding, options, Access, and Enumerable" do
      empty = OrderedObject.new()
      assert empty == %OrderedObject{values: []}
      assert Encoder.typeof(empty) == :object
      assert {:ok, "{}"} = Encoder.encode(empty)
      assert ExJSON.encode!(empty) == "{}"
      assert ExJSON.encode!(empty, escape: :html_safe) == "{}"

      obj = OrderedObject.new([{"z", 1}, {"a", "</script>"}, {"m", 3}])
      assert {:ok, ~S({"z":1,"a":"</script>","m":3})} = Encoder.encode(obj)
      assert ExJSON.encode!(obj) == ~S({"z":1,"a":"</script>","m":3})

      assert ExJSON.encode!(obj, escape: :html_safe) ==
               ~S({"z":1,"a":"\u003C\/script>","m":3})

      dup = OrderedObject.new([{:foo, 1}, {"foo", 2}])
      assert {:error, {:duplicate_key, "foo"}} = ExJSON.encode(dup, maps: :strict)

      assert obj["a"] == "</script>"
      assert obj["missing"] == nil
      assert Access.fetch(obj, "z") == {:ok, 1}
      assert Access.fetch(obj, "missing") == :error

      {old, updated} = Access.get_and_update(obj, "a", fn v -> {v, "updated"} end)
      assert old == "</script>"
      assert updated.values == [{"z", 1}, {"a", "updated"}, {"m", 3}]

      {popped, after_pop} = Access.get_and_update(obj, "a", fn _ -> :pop end)
      assert popped == "</script>"
      assert after_pop.values == [{"z", 1}, {"m", 3}]

      {nil, inserted} = Access.get_and_update(obj, "new", fn nil -> {nil, 9} end)
      assert inserted.values == [{"z", 1}, {"a", "</script>"}, {"m", 3}, {"new", 9}]

      {nil, unchanged} = Access.get_and_update(obj, "absent", fn nil -> :pop end)
      assert unchanged == obj

      assert_raise RuntimeError, fn ->
        Access.get_and_update(obj, "z", fn _ -> :invalid end)
      end

      assert_raise RuntimeError, fn ->
        Access.get_and_update(obj, "absent", fn _ -> :invalid end)
      end

      assert {1, %OrderedObject{values: [{"a", "</script>"}, {"m", 3}]}} = Access.pop(obj, "z")
      assert {nil, ^obj} = Access.pop(obj, "absent")
      assert {:fallback, ^obj} = OrderedObject.pop(obj, "absent", :fallback)

      # Exact key comparison (===) keeps 1 and 1.0 distinct across fetch, pop, and get_and_update.
      num_obj = OrderedObject.new([{1, :int_val}])
      assert Access.fetch(num_obj, 1) == {:ok, :int_val}
      assert Access.fetch(num_obj, 1.0) == :error
      assert OrderedObject.pop(num_obj, 1.0, :missing) == {:missing, num_obj}
      assert Access.pop(num_obj, 1) == {:int_val, OrderedObject.new([])}

      assert {nil, updated_num} =
               Access.get_and_update(num_obj, 1.0, fn nil -> {nil, :float_val} end)

      assert updated_num.values == [{1, :int_val}, {1.0, :float_val}]

      # Popping a duplicate key returns the first value and removes all exact matches.
      dup_obj = OrderedObject.new([{"a", 1}, {"b", 2}, {"a", 3}])
      assert {1, %OrderedObject{values: [{"b", 2}]}} = Access.pop(dup_obj, "a")

      assert Enumerable.count(empty) == {:ok, 0}
      assert Enum.empty?(empty)
      assert Enum.member?(empty, {"a", 1}) == false
      assert Enum.slice(empty, 0, 2) == []
      assert Enum.to_list(empty) == []

      assert Enum.count(obj) == 3
      assert Enum.member?(obj, {"z", 1}) == true
      assert Enum.slice(obj, 0, 2) == [{"z", 1}, {"a", "</script>"}]
      assert Enum.map(obj, fn {k, _v} -> k end) == ["z", "a", "m"]
    end
  end

  describe "decode/2 :objects and :floats options" do
    test "decodes objects into OrderedObject preserving exact key order and duplicates" do
      json = ~S({"z":1,"a":{"d":4,"b":3},"empty":{},"z":9})

      decoded = ExJSON.decode!(json, objects: :ordered_objects)

      assert decoded ==
               OrderedObject.new([
                 {"z", 1},
                 {"a", OrderedObject.new([{"d", 4}, {"b", 3}])},
                 {"empty", OrderedObject.new([])},
                 {"z", 9}
               ])

      assert ExJSON.encode!(decoded) == json

      atom_ordered = ExJSON.decode!(~S({"b":2,"a":1}), objects: :ordered_objects, keys: :atoms)
      assert atom_ordered == OrderedObject.new([{:b, 2}, {:a, 1}])
    end

    test "decodes JSON floats into Decimal structs while keeping integers as integers" do
      json = ~S([0,-0,42,-42,0.0,-0.0,0.5,-0.5,12.340,1e5,1E-5,0e1,-0e1,1.5e+2,1.5E-2,1e500])

      decoded = ExJSON.decode!(json, floats: :decimals)

      assert decoded == [
               0,
               0,
               42,
               -42,
               Decimal.new("0.0"),
               Decimal.new("-0.0"),
               Decimal.new("0.5"),
               Decimal.new("-0.5"),
               Decimal.new("12.340"),
               Decimal.new("1e5"),
               Decimal.new("1E-5"),
               Decimal.new("0e1"),
               Decimal.new("-0e1"),
               Decimal.new("1.5e+2"),
               Decimal.new("1.5E-2"),
               Decimal.new("1e500")
             ]

      jason_decoded = Jason.decode!(json, floats: :decimals)

      for {ex_val, js_val} <- Enum.zip(decoded, jason_decoded) do
        if is_struct(ex_val, Decimal) do
          assert Decimal.equal?(ex_val, js_val)
        else
          assert ex_val == js_val
        end
      end

      assert {:error, :unexpected_end_of_buffer} = ExJSON.decode("1.5e", floats: :decimals)
      assert {:error, :unexpected_end_of_buffer} = ExJSON.decode("1.5e+", floats: :decimals)
      assert {:error, :unexpected_end_of_buffer} = ExJSON.decode("0e-", floats: :decimals)
      assert {:error, {:unexpected_token, "x"}} = ExJSON.decode("1.5ex", floats: :decimals)

      assert {:error, {:unexpected_token, "1e99999"}} =
               ExJSON.decode("1e99999", floats: :decimals)

      assert {:error, {:unexpected_token, "1"}} = ExJSON.decode("01", floats: :decimals)
    end

    test "raises ArgumentError for invalid :objects or :floats option values" do
      assert_raise ArgumentError, fn -> ExJSON.decode("{}", objects: :bogus) end
      assert_raise ArgumentError, fn -> ExJSON.decode("{}", floats: :bogus) end
    end
  end

  describe "byte-position decode errors and bounded token previews" do
    test "reports exact byte positions on decode!/1 and decode!/2 for binaries and charlists" do
      err0 = assert_raise UnexpectedTokenError, fn -> ExJSON.decode!("bad") end
      assert err0.position == 0
      assert Exception.message(err0) == "Invalid JSON - unexpected token at position 0 >>bad<<"

      err1 = assert_raise UnexpectedTokenError, fn -> ExJSON.decode!(~S({"a":1, "b": bad})) end
      assert err1.position == 13
      assert Exception.message(err1) =~ "at position 13 >>bad}<<"

      err_hex = assert_raise UnexpectedTokenError, fn -> ExJSON.decode!(~S({"a":"\u123g"})) end
      assert err_hex.position == 11

      err_ovf = assert_raise UnexpectedTokenError, fn -> ExJSON.decode!(~S({"a":1e9999})) end
      assert err_ovf.position == 5
      assert Exception.message(err_ovf) =~ "at position 5 >>1e9999<<"

      err_rep_obj =
        assert_raise UnexpectedTokenError, fn ->
          ExJSON.decode!(~S({"a":"1e9999","b":1e9999}))
        end

      assert err_rep_obj.token == "1e9999"
      assert err_rep_obj.position == 18

      err_rep_arr =
        assert_raise UnexpectedTokenError, fn ->
          ExJSON.decode!(~S(["1e9999", 1e9999]))
        end

      assert err_rep_arr.token == "1e9999"
      assert err_rep_arr.position == 11

      err_rep_frac =
        assert_raise UnexpectedTokenError, fn ->
          ExJSON.decode!(~S({"a":"1.5e9999","b":1.5e9999}))
        end

      assert err_rep_frac.token == "1.5e9999"
      assert err_rep_frac.position == 20

      err_rep_cl =
        assert_raise UnexpectedTokenError, fn ->
          ExJSON.decode!(~c"{\"a\":\"1e9999\",\"b\":1e9999}")
        end

      assert err_rep_cl.token == ~c"1e9999"
      assert err_rep_cl.position == 18

      err_rep_opts =
        assert_raise UnexpectedTokenError, fn ->
          ExJSON.decode!(~S({"a":"1e9999","b":1e9999}), keys: :atoms)
        end

      assert err_rep_opts.token == "1e9999"
      assert err_rep_opts.position == 18

      err_rep_dec =
        assert_raise UnexpectedTokenError, fn ->
          ExJSON.decode!(~S({"a":"1e99999","b":1e99999}), floats: :decimals)
        end

      assert err_rep_dec.token == "1e99999"
      assert err_rep_dec.position == 19

      err_rep_dec_cl =
        assert_raise UnexpectedTokenError, fn ->
          ExJSON.decode!(~c"{\"a\":\"1e99999\",\"b\":1e99999}", floats: :decimals)
        end

      assert err_rep_dec_cl.token == ~c"1e99999"
      assert err_rep_dec_cl.position == 19

      assert {:error, {:unexpected_token, "1e9999"}} =
               ExJSON.decode(~S({"a":"1e9999","b":1e9999}))

      assert {:error, {:unexpected_token, "1e99999"}} =
               ExJSON.decode(~S({"a":"1e99999","b":1e99999}), floats: :decimals)

      assert {:error, {:unexpected_token, "1e9999"}} =
               ExJSON.Parser.parse(~S({"a":"1e9999","b":1e9999}))

      assert {:error, {:unexpected_token, "1e9999"}} = ExJSON.Parser.Number.parse("1e9999}")

      err_eof = assert_raise UnexpectedEndOfBufferError, fn -> ExJSON.decode!("[1,") end
      assert err_eof.position == 3
      assert Exception.message(err_eof) == "Invalid JSON - unexpected end of buffer at position 3"

      err_cl = assert_raise UnexpectedTokenError, fn -> ExJSON.decode!(~c"{\"a\": bad}") end
      assert err_cl.position == 6

      err_cl_eof = assert_raise UnexpectedEndOfBufferError, fn -> ExJSON.decode!(~c"[1,") end
      assert err_cl_eof.position == 3

      err_opts =
        assert_raise UnexpectedTokenError, fn ->
          ExJSON.decode!(~S({"a": bad}), keys: :atoms)
        end

      assert err_opts.position == 6

      err_opts_cl =
        assert_raise UnexpectedTokenError, fn ->
          ExJSON.decode!(~c"{\"a\": bad}", keys: :atoms)
        end

      assert err_opts_cl.position == 6

      err_opts_cl_eof =
        assert_raise UnexpectedEndOfBufferError, fn ->
          ExJSON.decode!(~c"[1,", keys: :atoms)
        end

      assert err_opts_cl_eof.position == 3

      err_opts_bad_cl =
        assert_raise UnexpectedTokenError, fn ->
          ExJSON.decode!([0xD800], keys: :atoms)
        end

      assert err_opts_bad_cl.position == nil

      err_opts_bits =
        assert_raise UnexpectedTokenError, fn ->
          ExJSON.decode!(<<1::1>>, keys: :atoms)
        end

      assert err_opts_bits.position == nil
    end

    test "truncates long token previews safely at UTF-8 boundaries and caps invalid bytes" do
      long_ascii = String.duplicate("x", 200)
      err = assert_raise UnexpectedTokenError, fn -> ExJSON.decode!(long_ascii) end
      assert err.token == long_ascii
      msg = Exception.message(err)
      assert String.ends_with?(msg, "...<<")
      assert byte_size(msg) < 140

      long_utf8 = "a" <> String.duplicate("é", 100)
      utf8_msg = Exception.message(%UnexpectedTokenError{token: long_utf8})
      assert String.valid?(utf8_msg)
      assert String.ends_with?(utf8_msg, "...<<")
      assert byte_size(utf8_msg) < 140

      long_invalid = :binary.copy(<<0xFF>>, 200)
      inv_msg = Exception.message(%UnexpectedTokenError{token: long_invalid})
      assert String.valid?(inv_msg)
      assert String.ends_with?(inv_msg, "...<<")

      long_cl = String.to_charlist(long_ascii)
      cl_msg = Exception.message(%UnexpectedTokenError{token: long_cl})
      assert String.ends_with?(cl_msg, "...<<")

      assert UnexpectedTokenError.token_position("abc", "xyz") == nil
      assert UnexpectedTokenError.token_position("abc", [0xD800]) == nil
      assert UnexpectedTokenError.token_position("abc", [?a | ?b]) == nil
      assert UnexpectedTokenError.token_position("abc", :atom) == nil
    end
  end

  describe "ExJSON.Helpers" do
    test "pre-encodes json_map/1 and json_map_take/2 into fragments preserving order and options" do
      assert ExJSON.encode!(Helpers.json_map([])) == "{}"

      parent = self()

      frag =
        Helpers.json_map(
          first:
            (
              send(parent, :evaluated_once)
              "</script>"
            ),
          second: 42
        )

      assert_received :evaluated_once
      refute_received :evaluated_once

      assert %Fragment{} = frag
      assert ExJSON.encode!(frag) == ~S({"first":"</script>","second":42})

      assert ExJSON.encode!(frag, escape: :html_safe) ==
               ~S({"first":"\u003C\/script>","second":42})

      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(frag)) ==
               ~S({"first":"</script>","second":42})

      special = Helpers.json_map("a/b": "1/2", "x<y": "<tag>", café: "€", _: "u")
      assert ExJSON.encode!(special, escape: :html_safe) =~ ~S("a\/b":"1\/2")
      assert ExJSON.encode!(special, escape: :unicode_safe) =~ ~S("caf\u00E9":"\u20AC")

      map = %{a: 1, b: "</script>", c: 3}
      taken = Helpers.json_map_take(map, [:c, :b])
      assert ExJSON.encode!(taken) == ~S({"c":3,"b":"</script>"})
      assert ExJSON.encode!(taken, escape: :html_safe) == ~S({"c":3,"b":"\u003C\/script>"})
      assert ExJSON.encode!(Helpers.json_map_take(map, [])) == "{}"

      assert_raise ArgumentError, fn ->
        Helpers.json_map_take(%{a: 1}, [:a, :missing])
      end

      assert_raise ArgumentError, fn ->
        Helpers.json_map_take(:not_a_map, [])
      end
    end

    test "raises ArgumentError at compile time for invalid json_map/1 or json_map_take/2 args" do
      bad_exprs = [
        quote(do: ExJSON.Helpers.json_map(:not_kw)),
        quote(do: ExJSON.Helpers.json_map(a: 1, a: 2)),
        quote(do: ExJSON.Helpers.json_map_take(%{}, ["not_atom"])),
        quote(do: ExJSON.Helpers.json_map_take(%{}, [:a, :a]))
      ]

      for expr <- bad_exprs do
        quoted =
          quote do
            require ExJSON.Helpers
            unquote(expr)
          end

        assert_raise ArgumentError, fn ->
          Code.eval_quoted(quoted)
        end
      end
    end
  end

  describe "ExJSON.Sigil" do
    test "decodes static and interpolated ~j and raw ~J sigils with modifiers" do
      assert ~j(0) == 0
      assert ~j([1, 2, 3]) == [1, 2, 3]
      assert ~j({"a": 1})a == %{a: 1}
      assert ~j({"a": 1})A == %{a: 1}
      assert ~j("hello")r == "hello"
      assert ~j("hello")c == "hello"

      val = 42
      assert ~j({"a": #{val}})a == %{a: 42}

      long_val = String.duplicate("v", 100)
      pad = String.duplicate("x", 10_000)
      copied = ~j({"v":"#{long_val}","pad":"#{pad}"})c
      assert :binary.referenced_byte_size(copied["v"]) == 100

      assert ~J({"u": "\u0041", "raw": "#{not_interpolated}"})a == %{
               u: "A",
               raw: "\#{not_interpolated}"
             }

      assert_raise ArgumentError, ~r/unknown sigil modifier "z"/, fn ->
        Code.eval_quoted(
          quote do
            import ExJSON.Sigil
            ~j({})z
          end
        )
      end
    end
  end
end
