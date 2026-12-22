defmodule ExJSON.EncodeOptionsAndDeriveTest do
  use ExUnit.Case, async: true

  alias ExJSON.Encoder
  alias ExJSON.EncoderTestSupport.CustomError
  alias ExJSON.EncoderTestSupport.CustomValid
  alias ExJSON.EncoderTestSupport.DerivedAll
  alias ExJSON.EncoderTestSupport.DerivedEmpty
  alias ExJSON.EncoderTestSupport.DerivedExcept
  alias ExJSON.EncoderTestSupport.DerivedOnly
  alias ExJSON.EncoderTestSupport.DerivedSpecialKeys
  alias ExJSON.EncoderTestSupport.ExternalStruct
  alias ExJSON.EncoderTestSupport.PlainStruct
  alias ExJSON.Formatter
  alias ExJSON.Fragment
  alias ExJSON.OrderedObject

  describe "standard calendar and Decimal encoders" do
    test "encodes Date, Time, NaiveDateTime, DateTime, and Decimal identically to Jason" do
      values = [
        ~D[2026-12-21],
        ~T[14:30:05.123456],
        ~N[2026-12-21 14:30:05],
        ~U[2026-12-21 14:30:05Z],
        Decimal.new("12.34"),
        Decimal.new("-0.0000001"),
        Decimal.new("100000000000000000000")
      ]

      for val <- values do
        expected = Jason.encode!(val)
        assert Encoder.typeof(val) == :string
        assert {:ok, ^expected} = Encoder.encode(val)
        assert {:ok, ^expected} = ExJSON.encode(val)
        assert ExJSON.encode!(val) == expected
        assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(val)) == expected
        assert ExJSON.encode!(val, escape: :html_safe) == expected
        assert ExJSON.encode!(val, escape: :unicode_safe) == expected

        wrapped = %{"v" => [val]}
        assert ExJSON.encode!(wrapped) == Jason.encode!(wrapped)
      end
    end

    if Code.ensure_loaded?(Duration) do
      test "encodes Elixir 1.17+ Duration structs as ISO 8601 JSON strings" do
        durations = [
          Duration.new!(hour: 1, minute: 30, second: 5),
          Duration.new!(year: 1, month: 2, day: 3, microsecond: {123_456, 6}),
          Duration.new!(second: -5)
        ]

        for dur <- durations do
          expected = <<?", Duration.to_iso8601(dur)::binary, ?">>
          assert Encoder.typeof(dur) == :string
          assert {:ok, ^expected} = Encoder.encode(dur)
          assert {:ok, ^expected} = ExJSON.encode(dur)
          assert ExJSON.encode!(dur) == expected
          assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(dur)) == expected
          assert ExJSON.encode!(dur, escape: :html_safe) == expected
          assert ExJSON.encode!(dur, escape: :javascript_safe) == expected
          assert ExJSON.encode!(dur, escape: :unicode_safe) == expected
          assert ExJSON.encode!(%{"d" => [dur]}) == ~s({"d":[#{expected}]})
          assert ExJSON.encode!(%{"d" => [dur]}, escape: :html_safe) == ~s({"d":[#{expected}]})

          assert_stdlib_duration_parity(dur)
        end
      end
    end
  end

  describe "@derive ExJSON.Encoder" do
    test "encodes @derive ExJSON.Encoder structs omitting :__struct__" do
      ts = ~U[2026-12-21 14:30:05Z]
      item = %DerivedAll{id: 7, name: "Ada", inserted_at: ts}

      assert Encoder.typeof(item) == :object
      {:ok, direct} = Encoder.encode(item)
      assert ExJSON.encode!(item) == direct
      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(item)) == direct

      assert ExJSON.decode!(direct) == %{
               "id" => 7,
               "name" => "Ada",
               "inserted_at" => "2026-12-21T14:30:05Z"
             }
    end

    test "respects :only key order, :except exclusions, empty field lists, and Protocol.derive/3" do
      only = %DerivedOnly{id: 1, name: "Grace", secret: "top-secret"}
      assert ExJSON.encode!(only) == ~S({"name":"Grace","id":1})
      assert {:ok, ~S({"name":"Grace","id":1})} = Encoder.encode(only)

      except = %DerivedExcept{id: 2, name: "Alan", secret: "s", internal: "i"}
      assert ExJSON.decode!(ExJSON.encode!(except)) == %{"id" => 2, "name" => "Alan"}

      empty = %DerivedEmpty{secret: "hidden"}
      assert ExJSON.encode!(empty) == "{}"
      assert {:ok, "{}"} = Encoder.encode(empty)
      assert ExJSON.encode!(empty, escape: :html_safe) == "{}"

      ext = %ExternalStruct{label: "public", hidden: "private"}
      assert ExJSON.encode!(ext) == ~S({"label":"public"})
    end

    test "propagates escape modes, strict maps, and errors into derived structs" do
      only = %DerivedOnly{id: %{:a => 1, "a" => 2}, name: "</script>"}
      assert ExJSON.encode!(only, escape: :html_safe) =~ "\\u003C\\/script>"
      assert {:error, {:duplicate_key, "a"}} = ExJSON.encode(only, maps: :strict)

      bad = %DerivedOnly{id: 1, name: <<0xFF>>}
      assert {:error, :invalid_utf8} = Encoder.encode(bad)
      assert {:error, :invalid_utf8} = ExJSON.encode(bad)
      assert {:error, :invalid_utf8} = ExJSON.encode(bad, escape: :html_safe)

      special = %DerivedSpecialKeys{"a/b": "1/2", "x<y": "<tag>", café: "€", _: "u"}

      for mode <- [:json, :html_safe, :javascript_safe, :unicode_safe] do
        encoded = ExJSON.encode!(special, escape: mode)
        expected = Jason.encode!(Map.from_struct(special), escape: mode)
        assert ExJSON.decode!(encoded) == ExJSON.decode!(expected)

        assert encoded == expected or
                 ExJSON.decode!(encoded) ==
                   Map.new(Map.from_struct(special), fn {k, v} -> {Atom.to_string(k), v} end)
      end

      assert ExJSON.encode!(special, escape: :html_safe) =~ ~S("a\/b":"1\/2")
      assert ExJSON.encode!(special, escape: :html_safe) =~ ~S("x\u003Cy":"\u003Ctag>")
      assert ExJSON.encode!(special, escape: :unicode_safe) =~ ~S("caf\u00E9":"\u20AC")
    end

    test "raises ArgumentError at compile time for invalid @derive options" do
      bad_specs = [
        {ExJSON.Encoder, only: [:missing]},
        {ExJSON.Encoder, except: [:missing]},
        {ExJSON.Encoder, only: [:a], except: [:b]},
        {ExJSON.Encoder, only: [:a, :a]},
        {ExJSON.Encoder, only: :not_a_list},
        {ExJSON.Encoder, unknown: [:a]},
        {ExJSON.Encoder, [:a]},
        {ExJSON.Encoder, :not_a_list}
      ]

      for {spec, idx} <- Enum.with_index(bad_specs) do
        mod = Module.concat([ExJSON, InvalidDeriveTestMod, :"Case#{idx}"])

        quoted =
          quote do
            defmodule unquote(mod) do
              @derive unquote(Macro.escape(spec))
              defstruct [:a, :b]
            end
          end

        assert_raise ArgumentError, fn ->
          Code.compile_quoted(quoted)
        end
      end
    end
  end

  describe "encode/2 escape modes" do
    test "matches Jason across :json, :html_safe, :javascript_safe, and :unicode_safe" do
      samples = [
        "",
        "plain ascii 123",
        "</script><div a=\"1\"><!--",
        "line" <> <<0x2028::utf8>> <> "para" <> <<0x2029::utf8>> <> "end",
        "café ß ā Ω € 中 😀 👨‍👩‍👧‍👦",
        Enum.map_join(0x00..0x1F, &<<&1>>),
        %{"k/1" => "a<b"},
        %{"u" => "é" <> <<0x2028::utf8>>},
        %{"k/1" => "a<b", "u" => "é" <> <<0x2028::utf8>>},
        [1, 2.5, true, false, nil, :sym, "a/b<c>"],
        [a: "</script>", b: "€"]
      ]

      for mode <- [:json, :html_safe, :javascript_safe, :javascript, :unicode_safe, :unicode],
          sample <- samples do
        encoded = ExJSON.encode!(sample, escape: mode)
        assert {:ok, ^encoded} = ExJSON.encode(sample, escape: mode)
        assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(sample, escape: mode)) == encoded
        assert {:ok, io} = ExJSON.encode_to_iodata(sample, escape: mode)
        assert IO.iodata_to_binary(io) == encoded
        assert_escape_parity(sample, encoded, mode)
      end

      assert ExJSON.encode!({1, "</script>"}, escape: :html_safe) == ~S([1,"\u003C\/script>"])
      assert ExJSON.encode!({}, escape: :html_safe) == "[]"
      assert ExJSON.encode!(%{}, escape: :html_safe) == "{}"
      assert ExJSON.encode!([], escape: :html_safe) == "[]"
      assert ExJSON.encode!([{:a, 1}, "x/y"], escape: :html_safe) == ~S([["a",1],"x\/y"])
      assert ExJSON.encode!(%{1 => "a/b"}, escape: :html_safe) == ~S({"1":"a\/b"})
      assert ExJSON.encode!(%{}, pretty: false) == "{}"
      assert ExJSON.Encoder.Options.encode_pairs([], {:html_safe, :naive, nil}) == "{}"
      assert ExJSON.encode!(%CustomValid{value: 9}, escape: :html_safe) == ~S({"custom":9})

      plain = %PlainStruct{name: "</script>", count: 1}

      assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
               ExJSON.encode(plain, escape: :html_safe)

      assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
               ExJSON.encode_to_iodata(plain, escape: :html_safe)

      assert_raise Protocol.UndefinedError, fn -> ExJSON.encode!(plain, escape: :html_safe) end

      assert_raise Protocol.UndefinedError, fn ->
        ExJSON.encode_to_iodata!(plain, escape: :html_safe)
      end

      for non_json <- [self(), make_ref(), fn -> :ok end] do
        assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
                 ExJSON.encode(non_json, escape: :html_safe)

        assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
                 ExJSON.encode_to_iodata(non_json, escape: :html_safe)

        assert_raise Protocol.UndefinedError, fn ->
          ExJSON.encode!(non_json, escape: :html_safe)
        end

        assert_raise Protocol.UndefinedError, fn ->
          ExJSON.encode_to_iodata!(non_json, escape: :html_safe)
        end
      end
    end

    test "rejects invalid UTF-8 and non-binary bitstrings under every escape mode" do
      for mode <- [:json, :html_safe, :javascript_safe, :unicode_safe] do
        for bad <- [<<0xFF>>, <<0xC3>>, <<0xED, 0xA0, 0x80>>, "ok" <> <<0xFF>>] do
          assert {:error, :invalid_utf8} = ExJSON.encode(bad, escape: mode)
          assert {:error, :invalid_utf8} = ExJSON.encode_to_iodata(bad, escape: mode)
          assert_raise ExJSON.Encoder.Error, fn -> ExJSON.encode!(bad, escape: mode) end
          assert_raise ExJSON.Encoder.Error, fn -> ExJSON.encode_to_iodata!(bad, escape: mode) end
        end

        assert {:error, :invalid_bitstring} = ExJSON.encode(<<1::1>>, escape: mode)
      end
    end
  end

  describe "encode/2 maps: :strict" do
    test "rejects colliding encoded keys in maps and keyword lists" do
      assert {:error, {:duplicate_key, "foo"}} =
               ExJSON.encode(%{:foo => 1, "foo" => 2}, maps: :strict)

      assert {:error, {:duplicate_key, "a"}} = ExJSON.encode([a: 1, a: 2], maps: :strict)

      assert {:error, {:duplicate_key, "a"}} =
               ExJSON.encode_to_iodata(%{"nested" => %{:a => 1, "a" => 2}}, maps: :strict)

      err =
        assert_raise ExJSON.Encoder.Error, fn ->
          ExJSON.encode!(%{:foo => 1, "foo" => 2}, maps: :strict)
        end

      assert Exception.message(err) ==
               "An error occurred while encoding the JSON object >>duplicate key: foo<<"

      assert ExJSON.encode!(%{}, maps: :strict) == "{}"
      assert ExJSON.encode!([], maps: :strict) == "[]"

      assert ExJSON.decode!(ExJSON.encode!(%{:foo => 1, "bar" => 2}, maps: :strict)) == %{
               "foo" => 1,
               "bar" => 2
             }

      assert ExJSON.decode!(ExJSON.encode!(%{1 => "a", 2 => "b"}, maps: :strict)) == %{
               "1" => "a",
               "2" => "b"
             }

      assert {:error, {:duplicate_key, "1"}} =
               ExJSON.encode(%{1 => "a", "1" => "b"}, maps: :strict)

      assert ExJSON.encode!(%{a: 1}, maps: :strict) == ~S({"a":1})
      assert ExJSON.encode!(%{"a" => 1}, maps: :strict) == ~S({"a":1})
      assert ExJSON.encode!([a: 1], maps: :strict) == ~S({"a":1})
      assert ExJSON.encode!([a: 1, b: 2], maps: :strict) == ~S({"a":1,"b":2})
      assert ExJSON.encode!([a: 1, b: 2, c: 3], maps: :strict) == ~S({"a":1,"b":2,"c":3})
      assert {:error, {:duplicate_key, "a"}} = ExJSON.encode([a: 1, b: 2, a: 3], maps: :strict)

      assert ExJSON.decode!(ExJSON.encode!(%{:a => 1, "b" => 2, 3 => "c"}, maps: :strict)) == %{
               "a" => 1,
               "b" => 2,
               "3" => "c"
             }

      assert ExJSON.decode!(ExJSON.encode!(%{:a => 1, :b => 2, "c" => 3}, maps: :strict)) == %{
               "a" => 1,
               "b" => 2,
               "c" => 3
             }

      assert ExJSON.decode!(ExJSON.encode!(%{"a" => 1, "b" => 2, :c => 3}, maps: :strict)) == %{
               "a" => 1,
               "b" => 2,
               "c" => 3
             }

      # Mixed-key maps in strict mode must encode every value strictly once (even when nested).
      parent = self()

      once_frag = fn tag, json ->
        ExJSON.Fragment.new(fn _opts ->
          send(parent, {:encoded, tag})
          json
        end)
      end

      mixed_atom_first = %{
        :a => once_frag.(:a, "1"),
        :b => %{:inner => once_frag.(:inner, "2"), "other" => once_frag.(:other, "3")},
        "c" => once_frag.(:c, "4")
      }

      assert ExJSON.decode!(ExJSON.encode!(mixed_atom_first, maps: :strict)) == %{
               "a" => 1,
               "b" => %{"inner" => 2, "other" => 3},
               "c" => 4
             }

      for tag <- [:a, :inner, :other, :c] do
        assert_received {:encoded, ^tag}
        refute_received {:encoded, ^tag}
      end

      mixed_bin_first = %{
        "k1" => once_frag.(:k1, "10"),
        "k2" => once_frag.(:k2, "20"),
        :k3 => once_frag.(:k3, "30")
      }

      assert ExJSON.decode!(ExJSON.encode!(mixed_bin_first, maps: :strict)) == %{
               "k1" => 10,
               "k2" => 20,
               "k3" => 30
             }

      for tag <- [:k1, :k2, :k3] do
        assert_received {:encoded, ^tag}
        refute_received {:encoded, ^tag}
      end

      mixed_dup = %{:dup => once_frag.(:dup_atom, "1"), "dup" => once_frag.(:dup_bin, "2")}
      assert {:error, {:duplicate_key, "dup"}} = ExJSON.encode(mixed_dup, maps: :strict)
      assert {:encoded, first_tag} = receive(do: (msg -> msg), after: (0 -> :none))
      assert first_tag in [:dup_atom, :dup_bin]
      refute_received {:encoded, _}

      for mode_opts <- [[escape: :html_safe], [maps: :strict]] do
        for arr <- [
              [%{}],
              [%{a: 1}],
              [""],
              ["hello"],
              [1000, -5],
              [1.5, 2.5],
              [nil, true, false, 1000, 1.5, "", "hi", %{}, %{k: 1}]
            ] do
          assert ExJSON.decode!(ExJSON.encode!(arr, mode_opts)) ==
                   ExJSON.decode!(ExJSON.encode!(arr))
        end
      end
    end
  end

  describe "encode/2 pretty printing and ExJSON.Formatter" do
    test "matches Jason pretty printing and supports custom formatter options" do
      single = %{"a" => %{"b" => [1, 2, %{}, []]}}
      assert ExJSON.encode!(single, pretty: true) == Jason.encode!(single, pretty: true)

      term = %{"a" => %{"b" => [1, 2, %{}, []]}, "c" => "x\"y\\z:{},[]"}
      compact = ExJSON.encode!(term)
      assert ExJSON.encode!(term, pretty: true) == Jason.Formatter.pretty_print(compact)

      custom_opts = [indent: "    ", line_separator: "\r\n", after_colon: ": "]

      assert ExJSON.encode!(term, pretty: custom_opts) ==
               Jason.Formatter.pretty_print(compact, custom_opts)

      html_pretty = ExJSON.encode!(%{"html" => "</script>"}, escape: :html_safe, pretty: true)
      assert html_pretty == "{\n  \"html\": \"\\u003C\\/script>\"\n}"
      assert ExJSON.decode!(html_pretty) == %{"html" => "</script>"}
    end

    test "writes strings, other values, and empty containers side by side" do
      list = ["a", "b", 1, "c", [2, "d"], [], {}, %{}, nil]

      assert ExJSON.encode!(list, pretty: true) == """
             [
               "a",
               "b",
               1,
               "c",
               [
                 2,
                 "d"
               ],
               [],
               [],
               {},
               null
             ]\
             """

      object = OrderedObject.new([{"s", "x"}, {"n", 1000}, {"o", %{"k" => "v"}}, {"e", [true]}])

      assert ExJSON.encode!(object, pretty: true) == """
             {
               "s": "x",
               "n": 1000,
               "o": {
                 "k": "v"
               },
               "e": [
                 true
               ]
             }\
             """

      custom_opts = [indent: "\t", line_separator: "\r\n", after_colon: ""]

      assert ExJSON.encode!(object, pretty: custom_opts) ==
               ~s({\r\n\t"s":"x",\r\n\t"n":1000,\r\n\t"o":{\r\n\t\t"k":"v"\r\n\t},) <>
                 ~s(\r\n\t"e":[\r\n\t\ttrue\r\n\t]\r\n})
    end

    test "gives the same text as compact encoding followed by ExJSON.Formatter" do
      styles = [
        true,
        [indent: "\t"],
        [line_separator: "\r\n"],
        [after_colon: ""],
        [indent: "", line_separator: "", after_colon: ""],
        [record_separator: "\n---\n"]
      ]

      for term <- pretty_terms(),
          term <- [term | nested_terms(term)],
          escape <- [:json, :html_safe, :javascript_safe, :unicode_safe],
          maps <- [:naive, :strict],
          sort_keys <- [false, true],
          opts = [escape: escape, maps: maps, sort_keys: sort_keys],
          compact = ExJSON.encode!(term, opts),
          style <- styles do
        formatter_opts = if style == true, do: [], else: style

        assert ExJSON.encode!(term, [pretty: style] ++ opts) ==
                 Formatter.pretty_print(compact, formatter_opts)
      end
    end

    test "reports the same error as compact encoding, also for terms with two errors" do
      invalid = [
        <<0xFF>>,
        <<1::3>>,
        self(),
        %PlainStruct{},
        %CustomError{},
        %{<<0xFF>> => 1},
        %{"a" => <<0xFF>>, "b" => self()},
        [a: <<0xFF>>, b: self()],
        %DerivedAll{id: <<0xFF>>, name: self()}
      ]

      duplicate = [
        %{:a => 1, "a" => 2},
        %{:a => <<0xFF>>, "a" => 2, "b" => self()},
        [a: 1, b: 2, a: 3],
        OrderedObject.new([{"a", 1}, {:a, <<0xFF>>}])
      ]

      for {terms, maps} <- [{invalid, :naive}, {invalid ++ duplicate, :strict}],
          term <- terms,
          term <- [term | nested_terms(term)],
          sort_keys <- [false, true],
          opts = [maps: maps, sort_keys: sort_keys] do
        assert {:error, _} = error = ExJSON.encode(term, opts)
        assert ExJSON.encode(term, [pretty: true] ++ opts) == error
        assert ExJSON.encode_to_iodata(term, [pretty: [indent: "\t"]] ++ opts) == error
      end
    end

    test "calls a fragment function once, with the options of compact encoding" do
      fragment =
        Fragment.new(fn opts ->
          send(self(), {:fragment_opts, opts})
          ~S({"a":[1]})
        end)

      # The keys have two types, so that maps: :strict must look for duplicates.
      term = %{:frag => fragment, "z" => 1}

      for opts <- [
            [],
            [escape: :html_safe],
            [maps: :strict],
            [escape: :html_safe, maps: :strict]
          ] do
        compact = ExJSON.encode!(term, opts)
        assert_received {:fragment_opts, compact_opts}

        assert ExJSON.encode!(term, [pretty: true] ++ opts) == Formatter.pretty_print(compact)
        assert_received {:fragment_opts, ^compact_opts}
        refute_received {:fragment_opts, _}
      end
    end

    test "formats and minimizes binaries, nested iodata, deep nesting, and multiple records" do
      pretty = Formatter.pretty_print(~s({"a":1}{"b":[2,3]}), record_separator: "\n---\n")
      assert pretty == "{\n  \"a\": 1\n}\n---\n{\n  \"b\": [\n    2,\n    3\n  ]\n}"

      assert Formatter.minimize(~s({ "a" : "x y" , "b": \n\n [1, 2]})) ==
               ~s({"a":"x y","b":[1,2]})

      assert Formatter.minimize(~s({"a":1} {"b":2}), record_separator: "\r\n") ==
               "{\"a\":1}\r\n{\"b\":2}"

      deep = Enum.reduce(1..20, 1, fn _, acc -> [acc] end)
      pretty_deep = ExJSON.encode!(deep, pretty: true)
      assert ExJSON.decode!(pretty_deep) == deep
      assert Formatter.minimize(pretty_deep) == ExJSON.encode!(deep)

      deep_obj = Enum.reduce(1..20, 1, fn i, acc -> %{"k#{i}" => acc, "b" => 2} end)
      pretty_deep_obj = ExJSON.encode!(deep_obj, pretty: true)
      assert ExJSON.decode!(pretty_deep_obj) == deep_obj
      assert Formatter.pretty_print("[1][2]") == "[\n  1\n]\n[\n  2\n]"

      assert Formatter.pretty_print(~s({\n        "a": [{"b": 1}]\n})) ==
               "{\n  \"a\": [\n    {\n      \"b\": 1\n    }\n  ]\n}"

      assert Formatter.pretty_print(~s({"a":1}{"b":[{}]}), indent: "", line_separator: "\n") ==
               "{\n\"a\": 1\n}\n{\n\"b\": [\n{}\n]\n}"

      assert Formatter.minimize("   \n  ") == ""
      assert Formatter.minimize("  {\"a\": 1}  ") == ~S({"a":1})

      split_iodata = [?{, "\"a\"", ?:, [?", ?x, ?\\, ?", ?y, ?"], ?}]
      assert Formatter.pretty_print(split_iodata) == "{\n  \"a\": \"x\\\"y\"\n}"
      assert Formatter.minimize(split_iodata) == ~S({"a":"x\"y"})

      bs_iodata = ["{\"a\":\"x\\", "\"y\"}"]
      assert Formatter.pretty_print(bs_iodata) == "{\n  \"a\": \"x\\\"y\"\n}"
    end
  end

  describe "encode/2 and Formatter option validation" do
    test "raises ArgumentError on unknown or invalid options" do
      assert_raise ArgumentError, fn -> ExJSON.encode(%{}, sort_keys: :yes) end
      assert_raise ArgumentError, fn -> ExJSON.encode!(%{}, sort_keys: :yes) end

      for opts <- [
            [escape: :bogus],
            [maps: :bogus],
            [pretty: :bogus],
            [pretty: [bogus: "x"]],
            [pretty: [:not_kw]],
            [sort_keys: :yes],
            [unknown: true],
            [:not_kw],
            :not_a_list
          ] do
        assert_raise ArgumentError, fn -> ExJSON.encode(%{}, opts) end
        assert_raise ArgumentError, fn -> ExJSON.encode!(%{}, opts) end
        assert_raise ArgumentError, fn -> ExJSON.encode_to_iodata(%{}, opts) end
        assert_raise ArgumentError, fn -> ExJSON.encode_to_iodata!(%{}, opts) end
      end

      assert_raise ArgumentError, fn -> Formatter.pretty_print("{}", :bad) end
      assert_raise ArgumentError, fn -> Formatter.pretty_print("{}", [:bad]) end
      assert_raise ArgumentError, fn -> Formatter.pretty_print("{}", unknown: "x") end
      assert_raise ArgumentError, fn -> Formatter.minimize("{}", :bad) end
      assert_raise ArgumentError, fn -> Formatter.minimize("{}", [:bad]) end
      assert_raise ArgumentError, fn -> Formatter.minimize("{}", unknown: "x") end
    end
  end

  describe "encode/2 sort_keys: true" do
    test "sorts map and keyword-list keys deterministically across nested containers and options" do
      map = %{
        "z" => 1,
        "a" => %{"d" => 4, "b" => 2, "c" => [%{y: 9, x: 8}]},
        "m" => true,
        10 => "ten",
        2 => "two"
      }

      expected = ~S({"10":"ten","2":"two","a":{"b":2,"c":[{"x":8,"y":9}],"d":4},"m":true,"z":1})
      assert ExJSON.encode!(map, sort_keys: true) == expected
      assert {:ok, ^expected} = ExJSON.encode(map, sort_keys: true)
      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(map, sort_keys: true)) == expected
      assert {:ok, io} = ExJSON.encode_to_iodata(map, sort_keys: true)
      assert IO.iodata_to_binary(io) == expected

      assert ExJSON.encode!(%{}, sort_keys: true) == "{}"
      assert ExJSON.encode!(%{"only" => 1}, sort_keys: true) == ~S({"only":1})

      assert ExJSON.encode!(%{z: 1, a: 2, m: 3}, sort_keys: false) |> ExJSON.decode!() == %{
               "z" => 1,
               "a" => 2,
               "m" => 3
             }

      # Keyword lists are sorted stably while OrderedObject keeps its explicit order.
      assert ExJSON.encode!([z: 1, a: 2, b: 3, a: 4], sort_keys: true) ==
               ~S({"a":2,"a":4,"b":3,"z":1})

      ord = ExJSON.OrderedObject.new([{"z", %{b: 2, a: 1}}, {"a", 0}])
      assert ExJSON.encode!(ord, sort_keys: true) == ~S({"z":{"a":1,"b":2},"a":0})

      # Logical UTF-8 key order holds even under :html_safe escaping.
      html_map = %{"<" => 1, "a" => "</script>", "/" => 2}

      assert ExJSON.encode!(html_map, sort_keys: true, escape: :html_safe) ==
               ~S({"\/":2,"\u003C":1,"a":"\u003C\/script>"})

      assert ExJSON.encode!(%{b: 2, a: 1}, sort_keys: true, pretty: true) ==
               "{\n  \"a\": 1,\n  \"b\": 2\n}"

      assert {:error, :invalid_utf8} = ExJSON.encode(%{<<0xFF>> => 1, "a" => 2}, sort_keys: true)
    end

    test "enforces maps: :strict alongside sort_keys: true" do
      assert {:error, {:duplicate_key, "a"}} =
               ExJSON.encode(%{:a => 1, "a" => 2, "b" => 3}, sort_keys: true, maps: :strict)

      assert {:error, {:duplicate_key, "a"}} =
               ExJSON.encode([b: 1, a: 2, a: 3], sort_keys: true, maps: :strict)

      assert {:error, {:duplicate_key, ~S(a\/b)}} =
               ExJSON.encode(%{:"a/b" => 1, "a/b" => 2},
                 sort_keys: true,
                 maps: :strict,
                 escape: :html_safe
               )

      assert ExJSON.encode!(%{b: 2, a: 1}, sort_keys: true, maps: :strict) == ~S({"a":1,"b":2})
      assert ExJSON.encode!(%{a: 1}, sort_keys: true, maps: :strict) == ~S({"a":1})

      dup_ord = ExJSON.OrderedObject.new([{:a, 1}, {"a", 2}])

      assert {:error, {:duplicate_key, "a"}} =
               ExJSON.encode(dup_ord, sort_keys: true, maps: :strict)
    end
  end

  describe "macro hygiene, custom encoder escaping, and formatter scalar boundaries" do
    alias ExJSON.EncoderTestSupport.CustomHtmlStruct
    alias ExJSON.EncoderTestSupport.DerivedReservedFieldNames
    require ExJSON.Helpers

    test "supports :opts, :cc, :other, and special-form fields in @derive and ExJSON.Helpers macros" do
      s = %DerivedReservedFieldNames{
        opts: 1,
        cc: "</script>",
        other: true,
        __ENV__: "env",
        __MODULE__: "mod"
      }

      assert ExJSON.decode!(ExJSON.encode!(s)) == %{
               "opts" => 1,
               "cc" => "</script>",
               "other" => true,
               "__ENV__" => "env",
               "__MODULE__" => "mod"
             }

      html_json = ExJSON.encode!(s, escape: :html_safe)
      refute String.contains?(html_json, "</script>")

      assert ExJSON.decode!(html_json) == %{
               "opts" => 1,
               "cc" => "</script>",
               "other" => true,
               "__ENV__" => "env",
               "__MODULE__" => "mod"
             }

      frag = ExJSON.Helpers.json_map(cc: 1, opts: "</script>", __ENV__: "e", __MODULE__: "m")

      assert ExJSON.encode!(frag) ==
               ~S({"cc":1,"opts":"</script>","__ENV__":"e","__MODULE__":"m"})

      assert ExJSON.encode!(frag, escape: :html_safe) ==
               ~S({"cc":1,"opts":"\u003C\/script>","__ENV__":"e","__MODULE__":"m"})

      taken =
        ExJSON.Helpers.json_map_take(
          %{cc: 10, opts: "<b>", __ENV__: 20, _: 30},
          [:cc, :opts, :__ENV__, :_]
        )

      assert ExJSON.encode!(taken) == ~S({"cc":10,"opts":"<b>","__ENV__":20,"_":30})

      assert ExJSON.encode!(taken, escape: :html_safe) ==
               ~S({"cc":10,"opts":"\u003Cb>","__ENV__":20,"_":30})
    end

    test "applies :html_safe, :javascript_safe, and :unicode_safe escaping to nested custom encoders" do
      payload = %{
        nested: %CustomHtmlStruct{
          html: "</script><script>alert(1)</script> \\/ \\\u2028\u2029",
          note: "café 😀"
        }
      }

      html = ExJSON.encode!(payload, escape: :html_safe)
      refute String.contains?(html, "</script>")
      refute String.contains?(html, "<")
      refute String.contains?(html, "\u2028")
      refute String.contains?(html, "\u2029")

      assert ExJSON.decode!(html) == %{
               "nested" => %{
                 "html" => "</script><script>alert(1)</script> \\/ \\\u2028\u2029",
                 "note" => "café 😀"
               }
             }

      js = ExJSON.encode!(payload, escape: :javascript_safe)
      refute String.contains?(js, "\u2028")
      refute String.contains?(js, "\u2029")
      assert ExJSON.decode!(js) == ExJSON.decode!(html)

      uni = ExJSON.encode!(payload, escape: :unicode_safe)
      assert String.contains?(uni, "\\u00E9")
      assert String.contains?(uni, "\\uD83D\\uDE00")
      assert Enum.all?(:binary.bin_to_list(uni), &(&1 < 128))
      assert ExJSON.decode!(uni) == ExJSON.decode!(html)
    end

    test "preserves record boundaries between top-level scalar values in ExJSON.Formatter" do
      assert Formatter.minimize("1\n2") == "1\n2"
      assert Formatter.pretty_print("1\n2") == "1\n2"
      assert Formatter.minimize("true\nfalse") == "true\nfalse"
      assert Formatter.pretty_print("true\nfalse") == "true\nfalse"
      assert Formatter.minimize(~S("a") <> "\n" <> ~S("b")) == ~S("a") <> "\n" <> ~S("b")
      assert Formatter.pretty_print(~S("a") <> "\n" <> ~S("b")) == ~S("a") <> "\n" <> ~S("b")

      mixed = ~s(1\n{"a":2}\n"x"\n[3]\nnull)
      assert Formatter.minimize(mixed) == mixed

      assert Formatter.minimize("{}1") == "{}\n1"
      assert Formatter.minimize("1{}") == "1\n{}"
      assert Formatter.minimize("1\n2\n3", record_separator: "\n---\n") == "1\n---\n2\n---\n3"

      assert Formatter.pretty_print("1\n2\n\"a\"",
               indent: "\t",
               line_separator: "\r\n",
               record_separator: "\n---\n"
             ) == "1\n---\n2\n---\n\"a\""
    end
  end

  if Code.ensure_loaded?(JSON.Encoder) do
    describe "Elixir 1.18+ JSON.Encoder interop" do
      test "encodes structs implementing JSON.Encoder across /1, /2 options, and protocol calls" do
        derived = %ExJSON.EncoderTestSupport.StdlibDerivedStruct{
          id: 7,
          payload: %{z: "</script>", a: 1},
          secret: "omit_me"
        }

        assert {:ok, direct} = Encoder.encode(derived)

        assert ExJSON.decode!(direct) == %{
                 "id" => 7,
                 "payload" => %{"a" => 1, "z" => "</script>"}
               }

        assert ExJSON.encode!(derived) == direct
        assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(derived)) == direct

        opts_json = ExJSON.encode!(derived, escape: :html_safe, sort_keys: true)
        assert opts_json == ~S({"id":7,"payload":{"a":1,"z":"\u003C\/script>"}})

        custom = %ExJSON.EncoderTestSupport.StdlibCustomStruct{tag: "<b>", data: %{b: 2, a: 1}}

        assert ExJSON.encode!(%{wrapped: [custom]}, escape: :html_safe, sort_keys: true) ==
                 ~S({"wrapped":[{"tag":"\u003Cb>","data":{"a":1,"b":2}}]})

        # UTF-8 byte lists returned by JSON.Encoder preserve byte semantics (not Latin-1 code points).
        assert ExJSON.encode!(%ExJSON.EncoderTestSupport.StdlibByteListStruct{}) == "\"é\""

        assert ExJSON.decode!(ExJSON.encode!(%ExJSON.EncoderTestSupport.StdlibByteListStruct{})) ==
                 "é"

        assert ExJSON.encode!(%ExJSON.EncoderTestSupport.StdlibByteListStruct{},
                 escape: :unicode_safe
               ) == ~S("\u00E9")

        # Raw HTML literals returned by custom JSON.Encoder are still escaped under :html_safe.
        raw_html =
          ExJSON.encode!(%{inner: %ExJSON.EncoderTestSupport.StdlibRawHtmlStruct{}},
            escape: :html_safe
          )

        refute String.contains?(raw_html, "</script>")

        assert ExJSON.decode!(raw_html) == %{
                 "inner" => %{"raw" => "</script><script>alert(1)</script>"}
               }

        # ExJSON.Encoder takes precedence when both protocols are implemented.
        both = %ExJSON.EncoderTestSupport.BothProtocolsStruct{value: 99}
        assert ExJSON.encode!(both) == ~S({"winner":"ex_json","value":99})
        assert ExJSON.encode!(both, escape: :html_safe) == ~S({"winner":"ex_json","value":99})

        # Invalid UTF-8 returned by a custom JSON.Encoder is rejected.
        bad = %ExJSON.EncoderTestSupport.StdlibInvalidUtf8Struct{}
        assert {:error, :invalid_utf8} = Encoder.encode(bad)
        assert {:error, :invalid_utf8} = ExJSON.encode(bad)
        assert {:error, :invalid_utf8} = ExJSON.encode(bad, escape: :html_safe)
        assert_raise ExJSON.Encoder.Error, fn -> ExJSON.encode!(bad) end

        # Plain structs without either protocol still raise Protocol.UndefinedError.
        assert {:error, %Protocol.UndefinedError{protocol: ExJSON.Encoder}} =
                 ExJSON.encode(%PlainStruct{name: "x", count: 1})
      end
    end
  end

  defp pretty_terms do
    [
      "",
      "a/b <c> é 😀 \u2028 \"\\\n",
      0,
      -256,
      1.5,
      nil,
      true,
      :atom,
      [],
      {},
      %{},
      ["a", "b"],
      ["a", 1, "b", [2], "c"],
      {1, "two", :three},
      [{:a, 1}, :b],
      %{"a" => "x", "b" => 1, "c" => [1, "x"]},
      %{a: 1, b: "x"},
      %{:a => 1, "b" => "x", 3 => nil, 1.5 => "y"},
      Map.new(1..40, &{"k#{&1}", &1}),
      Map.new(1..40, &{if(rem(&1, 2) == 0, do: &1, else: "k#{&1}"), "v"}),
      [b: 1, a: "x", c: [d: 2]],
      OrderedObject.new([]),
      OrderedObject.new([{"z", 1}, {:a, "x"}, {2, [1]}]),
      %DerivedAll{id: 1, name: "a/b", inserted_at: ~D[2026-12-21]},
      %DerivedOnly{id: [1], name: %{x: 1}},
      %DerivedEmpty{},
      %DerivedSpecialKeys{"a/b": 1, "x<y": "z", café: nil, _: [2]},
      Decimal.new("12.34"),
      %CustomValid{value: 1},
      Fragment.new(~S({"a":[1,{"b":"c"}],"d":{}})),
      Fragment.new([" [1, ", "\"x\"] "]),
      Fragment.new("1 [2]")
    ] ++ stdlib_encoder_terms()
  end

  if Code.ensure_loaded?(JSON.Encoder) do
    defp stdlib_encoder_terms do
      [%ExJSON.EncoderTestSupport.StdlibDerivedStruct{id: 1, payload: %{"a" => [1, "x"]}}]
    end
  else
    defp stdlib_encoder_terms, do: []
  end

  # ExJSON.Encoder.Pretty holds the text of the levels 0 to 16 and builds the text of deeper levels.
  defp nested_terms(term) do
    deep =
      Enum.reduce(1..17, term, fn depth, acc ->
        if rem(depth, 2) == 0, do: [acc, "s"], else: %{"k" => acc, "n" => 1}
      end)

    [
      [term, "s", term],
      %{"k" => term, "n" => 1},
      [k: "s", l: term],
      %DerivedAll{id: 1, name: term, inserted_at: "s"},
      deep
    ]
  end

  if Code.ensure_loaded?(JSON) do
    defp assert_stdlib_duration_parity(dur) do
      assert ExJSON.encode!(dur) == JSON.encode!(dur)
    end
  else
    defp assert_stdlib_duration_parity(_dur), do: :ok
  end

  defp assert_escape_parity(sample, encoded, _mode)
       when is_map(sample) and map_size(sample) > 1 do
    assert ExJSON.decode!(encoded) == sample
    assert Jason.decode!(encoded) == sample
  end

  defp assert_escape_parity(sample, encoded, mode) when is_binary(sample) do
    assert encoded == Jason.encode!(sample, escape: mode)
    assert ExJSON.decode!(encoded) == sample
  end

  defp assert_escape_parity(sample, encoded, mode) do
    if not (Keyword.keyword?(sample) and sample != []) do
      assert encoded == Jason.encode!(sample, escape: mode)
    end
  end
end
