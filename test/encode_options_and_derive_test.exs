defmodule ExJSON.EncodeOptionsAndDeriveTest do
  use ExUnit.Case, async: true

  alias ExJSON.Encoder
  alias ExJSON.EncoderTestSupport.CustomValid
  alias ExJSON.EncoderTestSupport.DerivedAll
  alias ExJSON.EncoderTestSupport.DerivedEmpty
  alias ExJSON.EncoderTestSupport.DerivedExcept
  alias ExJSON.EncoderTestSupport.DerivedOnly
  alias ExJSON.EncoderTestSupport.DerivedSpecialKeys
  alias ExJSON.EncoderTestSupport.ExternalStruct
  alias ExJSON.EncoderTestSupport.PlainStruct
  alias ExJSON.Formatter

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
      assert ExJSON.encode!(%{1 => "a/b"}, escape: :html_safe) == ~S({1:"a\/b"})
      assert ExJSON.encode!(%{}, pretty: false) == "{}"
      assert ExJSON.Encoder.Options.encode_pairs([], {:html_safe, :naive}) == "{}"
      assert ExJSON.encode!(%CustomValid{value: 9}, escape: :html_safe) == ~S({"custom":9})

      plain = %PlainStruct{name: "</script>", count: 1}
      assert ExJSON.encode!(plain, escape: :html_safe) =~ ~S("name":"\u003C\/script>")

      pid_html = ExJSON.encode!(self(), escape: :html_safe)
      assert pid_html =~ "\\u003C"
      assert ExJSON.decode!(pid_html) == inspect(self())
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

      assert ExJSON.encode!(%{1 => "a", 2 => "b"}, maps: :strict) in [
               "{1:\"a\",2:\"b\"}",
               "{2:\"b\",1:\"a\"}"
             ]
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

      split_iodata = [?{, "\"a\"", ?:, [?", ?x, ?\\, ?", ?y, ?"], ?}]
      assert Formatter.pretty_print(split_iodata) == "{\n  \"a\": \"x\\\"y\"\n}"
      assert Formatter.minimize(split_iodata) == ~S({"a":"x\"y"})

      bs_iodata = ["{\"a\":\"x\\", "\"y\"}"]
      assert Formatter.pretty_print(bs_iodata) == "{\n  \"a\": \"x\\\"y\"\n}"
    end
  end

  describe "encode/2 and Formatter option validation" do
    test "raises ArgumentError on unknown or invalid options" do
      for opts <- [
            [escape: :bogus],
            [maps: :bogus],
            [pretty: :bogus],
            [pretty: [bogus: "x"]],
            [pretty: [:not_kw]],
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
