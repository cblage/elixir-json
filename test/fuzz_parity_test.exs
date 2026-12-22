defmodule ExJSON.FuzzParityTest do
  use ExUnit.Case, async: true

  alias ExJSON.Formatter
  alias ExJSON.OrderedObject
  alias ExJSON.TestSupport.ReferenceJSON

  @seed {42, 1337, 9001}

  @string_alphabet [
    "a",
    "b",
    "Z",
    "0",
    " ",
    "\"",
    "\\",
    "/",
    "<",
    ">",
    "</script>",
    "\n",
    "\n\n",
    "\r",
    "\t",
    "\b",
    "\f",
    <<0x00>>,
    <<0x01>>,
    <<0x1F>>,
    <<0x2028::utf8>>,
    <<0x2029::utf8>>,
    "é",
    "ß",
    "€",
    "中",
    "😀",
    "👨‍👩‍👧‍👦"
  ]

  @boundary_floats [
    0.0,
    -0.0,
    1.5,
    -1.5,
    900_719_925_474_099.2,
    900_719_925_474_099.5,
    1.0e-300,
    -1.0e300,
    5.0e-324
  ]

  @boundary_ints [
    0,
    1,
    -1,
    42,
    255,
    256,
    -256,
    999_999_999_999_999_999,
    1_000_000_000_000_000_000,
    -1_000_000_000_000_000_000,
    12_345_678_901_234_567_890_123_456_789,
    -12_345_678_901_234_567_890_123_456_789
  ]

  @rich_documents [
    ~S({"a":1,"b":[true,false,null,-0.5,900719925474099.5,1.5e-2]}),
    ~S({"esc":"line1\nline2\t\"quoted\"\\slash\/end","uni":"\u0041\u00df\uD83D\uDE0D"}),
    ~S({"utf8":"héllo 世界 🌍","nested":{"arr":[{"k":"v"},[],{}]}}),
    ~S([0,-0,12345678901234567890,-12345678901234567890,0.000001,1e20]),
    "{\n    \"pretty\": [\n        \"alpha\",\n        \"beta\\n\\tgamma\",\n        42\n    ]\n}",
    ~S({"long":"aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa\"bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"})
  ]

  describe "deterministic randomized encode/decode parity with stdlib JSON" do
    test "round-trips 200 generated nested terms across binary, iodata, charlist, and pretty whitespace" do
      seed0 = :rand.seed_s(:exsss, @seed)

      {terms, _seed_end} =
        Enum.map_reduce(1..200, seed0, fn _i, rng ->
          gen_term(rng, 4)
        end)

      for {term, idx} <- Enum.with_index(terms) do
        encoded = ExJSON.encode!(term)
        assert {:ok, ^encoded} = ExJSON.encode(term)
        assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(term)) == encoded
        assert {:ok, iodata} = ExJSON.encode_to_iodata(term)
        assert IO.iodata_to_binary(iodata) == encoded

        decoded = ExJSON.decode!(encoded)
        ref_decoded = ReferenceJSON.decode!(encoded)
        assert decoded == term
        assert decoded == ref_decoded
        assert ExJSON.decode!(String.to_charlist(encoded)) == term

        if rem(idx, 5) == 0 do
          pretty = "\r\n  " <> encoded <> "\t\n"
          assert ExJSON.decode!(pretty) == term
        end
      end
    end
  end

  describe "exhaustive prefix truncation parity" do
    test "never crashes and matches stdlib JSON accept/reject at every prefix byte" do
      for doc <- @rich_documents, len <- 0..(byte_size(doc) - 1) do
        prefix = binary_part(doc, 0, len)
        assert_decode_parity(prefix)
      end
    end
  end

  describe "deterministic single-byte mutation fuzzing" do
    test "matches stdlib JSON across 300 single-byte mutations including invalid UTF-8 and control bytes" do
      seed0 = :rand.seed_s(:exsss, {99, 2026, 777})
      doc_count = length(@rich_documents)

      Enum.reduce(1..300, seed0, fn _i, rng ->
        {doc_idx, rng} = :rand.uniform_s(doc_count, rng)
        doc = Enum.at(@rich_documents, doc_idx - 1)
        {pos, rng} = :rand.uniform_s(byte_size(doc), rng)
        {byte, rng} = :rand.uniform_s(256, rng)

        idx = pos - 1
        head = binary_part(doc, 0, idx)
        tail = binary_part(doc, idx + 1, byte_size(doc) - idx - 1)
        mutated = <<head::binary, byte - 1, tail::binary>>

        assert_decode_parity(mutated)
        rng
      end)
    end
  end

  describe "concurrent encode and decode execution" do
    test "maintains exact parity across 32 concurrent workers" do
      seed0 = :rand.seed_s(:exsss, {7, 11, 13})
      {terms, _} = Enum.map_reduce(1..40, seed0, fn _i, rng -> gen_term(rng, 3) end)

      results =
        1..32
        |> Task.async_stream(
          fn worker_id ->
            for term <- terms do
              encoded = ExJSON.encode!(term)
              assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(term)) == encoded
              assert ExJSON.decode!(encoded) == term
            end

            for doc <- @rich_documents do
              assert ExJSON.decode!(doc) == ReferenceJSON.decode!(doc)
            end

            assert {:error, _} = ExJSON.decode(<<"{\"w\":", 0xFF, "}">>)
            worker_id
          end,
          max_concurrency: 32,
          ordered: false
        )
        |> Enum.map(fn {:ok, id} -> id end)
        |> Enum.sort()

      assert results == Enum.to_list(1..32)
    end
  end

  describe "randomized /2 encode options parity with Jason" do
    test "matches Jason across escape modes, maps: :strict, and pretty: true for maps and OrderedObjects" do
      seed0 = :rand.seed_s(:exsss, {101, 202, 303})
      {terms, _} = Enum.map_reduce(1..100, seed0, fn _i, rng -> gen_term(rng, 4) end)

      for term <- terms do
        assert_encode_opts_parity(term)
        {ex_ord, js_ord} = to_ordered_pair(term)
        assert_ordered_encode_parity(ex_ord, js_ord)
      end
    end
  end

  describe "randomized /2 decode options parity with Jason" do
    test "matches Jason across strings: :copy, keys: :copy, ordered_objects, and decimals" do
      seed0 = :rand.seed_s(:exsss, {404, 505, 606})
      {terms, _} = Enum.map_reduce(1..100, seed0, fn _i, rng -> gen_term(rng, 4) end)

      for term <- terms do
        encoded = ExJSON.encode!(term)
        assert ExJSON.decode!(encoded, strings: :copy) == term
        assert ExJSON.decode!(encoded, keys: :copy) == term

        ex_ord = ExJSON.decode!(encoded, objects: :ordered_objects)
        js_ord = Jason.decode!(encoded, objects: :ordered_objects)
        assert_ordered_parity(ex_ord, js_ord)
        assert ExJSON.encode!(ex_ord) == encoded

        ex_dec = ExJSON.decode!(encoded, floats: :decimals)
        js_dec = Jason.decode!(encoded, floats: :decimals)
        assert_decimal_parity(ex_dec, js_dec)
      end
    end

    test "matches reference accept/reject across prefix truncations and 200 mutations on /2 options" do
      opt_sets = [[strings: :copy], [objects: :ordered_objects], [floats: :decimals]]

      for doc <- @rich_documents, len <- 0..(byte_size(doc) - 1), opts <- opt_sets do
        prefix = binary_part(doc, 0, len)
        assert_decode_opts_parity(prefix, opts)
      end

      seed0 = :rand.seed_s(:exsss, {707, 808, 909})
      doc_count = length(@rich_documents)

      Enum.reduce(1..200, seed0, fn _i, rng ->
        {doc_idx, rng} = :rand.uniform_s(doc_count, rng)
        doc = Enum.at(@rich_documents, doc_idx - 1)
        {pos, rng} = :rand.uniform_s(byte_size(doc), rng)
        {byte, rng} = :rand.uniform_s(256, rng)

        idx = pos - 1
        head = binary_part(doc, 0, idx)
        tail = binary_part(doc, idx + 1, byte_size(doc) - idx - 1)
        mutated = <<head::binary, byte - 1, tail::binary>>

        for opts <- opt_sets, do: assert_decode_opts_parity(mutated, opts)
        rng
      end)
    end
  end

  describe "randomized ExJSON.Formatter parity with Jason.Formatter" do
    test "matches Jason.Formatter byte-for-byte across compact, pretty, multi-record, and custom opts" do
      seed0 = :rand.seed_s(:exsss, {111, 222, 333})
      {terms, _} = Enum.map_reduce(1..100, seed0, fn _i, rng -> gen_term(rng, 4) end)

      custom_opts = [
        indent: "\t",
        after_colon: "",
        line_separator: "\r\n",
        record_separator: "\n---\n"
      ]

      for {term, idx} <- Enum.with_index(terms) do
        compact = ExJSON.encode!(term)
        pretty = Formatter.pretty_print(compact)
        assert pretty == Jason.Formatter.pretty_print(compact)
        assert IO.iodata_to_binary(Formatter.pretty_print_to_iodata(compact)) == pretty
        assert ExJSON.decode!(pretty) == term

        min_from_pretty = Formatter.minimize(pretty)
        assert min_from_pretty == Jason.Formatter.minimize(pretty)
        assert min_from_pretty == Formatter.minimize(compact)
        assert IO.iodata_to_binary(Formatter.minimize_to_iodata(pretty)) == min_from_pretty

        if rem(idx, 4) == 0 do
          multi = compact <> "\n" <> pretty

          assert Formatter.pretty_print(multi, custom_opts) ==
                   Formatter.pretty_print(compact, custom_opts) <>
                     "\n---\n" <> Formatter.pretty_print(pretty, custom_opts)

          assert Formatter.minimize(multi, record_separator: "\n---\n") ==
                   compact <> "\n---\n" <> compact

          assert ExJSON.Stream.decode_many!(Formatter.minimize(multi)) == [term, term]

          if is_map(term) or is_list(term) do
            assert Formatter.pretty_print(multi, custom_opts) ==
                     Jason.Formatter.pretty_print(multi, custom_opts)

            assert Formatter.minimize(multi, record_separator: "\n---\n") ==
                     Jason.Formatter.minimize(multi, record_separator: "\n---\n")
          end
        end
      end
    end
  end

  describe "randomized ExJSON.Stream chunk-split round-trip fuzzing" do
    test "round-trips 80 encoded terms across random 1..19-byte chunk boundaries" do
      seed0 = :rand.seed_s(:exsss, {515, 616, 717})
      {terms, rng} = Enum.map_reduce(1..80, seed0, fn _i, r -> gen_term(r, 4) end)

      ndjson = terms |> ExJSON.Stream.encode!(sort_keys: true) |> Enum.into("")
      assert ExJSON.Stream.decode_many!(ndjson) == terms

      chunks = split_random_chunks(ndjson, rng, [])
      assert chunks |> ExJSON.Stream.decode!() |> Enum.to_list() == terms

      assert chunks |> ExJSON.Stream.decode() |> Enum.to_list() ==
               Enum.map(terms, &{:ok, &1})

      max_record_bytes =
        terms
        |> ExJSON.Stream.encode!(sort_keys: true, record_separator: "")
        |> Enum.map(&byte_size/1)
        |> Enum.max()

      assert chunks
             |> ExJSON.Stream.decode!(max_buffer_size: max_record_bytes)
             |> Enum.to_list() == terms
    end
  end

  defp split_random_chunks(<<>>, _rng, acc), do: :lists.reverse(acc)

  defp split_random_chunks(bin, rng, acc) do
    {size, rng} = :rand.uniform_s(19, rng)
    {insert_empty, rng} = :rand.uniform_s(5, rng)
    take = min(size, byte_size(bin))
    <<chunk::binary-size(^take), rest::binary>> = bin
    next_acc = if insert_empty == 1, do: ["", chunk | acc], else: [chunk | acc]
    split_random_chunks(rest, rng, next_acc)
  end

  defp assert_encode_opts_parity(term) do
    for mode <- [:html_safe, :javascript_safe, :unicode_safe] do
      encoded = ExJSON.encode!(term, escape: mode)
      assert {:ok, ^encoded} = ExJSON.encode(term, escape: mode)
      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(term, escape: mode)) == encoded
      assert {:ok, io} = ExJSON.encode_to_iodata(term, escape: mode)
      assert IO.iodata_to_binary(io) == encoded
      assert ExJSON.decode!(encoded) == term
      assert Jason.decode!(encoded) == term
      assert_escape_invariants(encoded, mode)
    end

    strict = ExJSON.encode!(term, maps: :strict)
    assert {:ok, ^strict} = ExJSON.encode(term, maps: :strict)
    assert ExJSON.decode!(strict) == term

    pretty = ExJSON.encode!(term, pretty: true)
    assert pretty == Formatter.pretty_print(ExJSON.encode!(term))
    assert {:ok, ^pretty} = ExJSON.encode(term, pretty: true)
    assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(term, pretty: true)) == pretty
    assert ExJSON.decode!(pretty) == term
  end

  defp assert_ordered_encode_parity(ex_ord, js_ord) do
    for opts <- [
          [escape: :html_safe],
          [escape: :javascript_safe],
          [escape: :unicode_safe],
          [maps: :strict],
          [pretty: true]
        ] do
      expected = Jason.encode!(js_ord, opts)
      assert ExJSON.encode!(ex_ord, opts) == expected
      assert IO.iodata_to_binary(ExJSON.encode_to_iodata!(ex_ord, opts)) == expected
    end
  end

  defp assert_escape_invariants(encoded, :html_safe) do
    refute String.contains?(encoded, "<")
    refute String.contains?(encoded, <<0x2028::utf8>>)
    refute String.contains?(encoded, <<0x2029::utf8>>)
  end

  defp assert_escape_invariants(encoded, :javascript_safe) do
    refute String.contains?(encoded, <<0x2028::utf8>>)
    refute String.contains?(encoded, <<0x2029::utf8>>)
  end

  defp assert_escape_invariants(encoded, :unicode_safe) do
    for <<byte <- encoded>>, do: assert(byte < 0x80)
  end

  defp assert_decode_opts_parity(input, opts) do
    case {ExJSON.decode(input, opts), ReferenceJSON.decode(input)} do
      {{:ok, _val}, {:ok, _ref_val}} ->
        _ = ExJSON.decode!(input, opts)
        :ok

      {{:error, _}, {:error, _}} ->
        assert_raise_decoder_opts_error(input, opts)

      {ex_res, ref_res} ->
        flunk(
          "options parity mismatch (#{inspect(opts)}) for #{inspect(input)}: " <>
            "ExJSON=#{inspect(ex_res)}, reference=#{inspect(ref_res)}"
        )
    end
  end

  defp assert_raise_decoder_opts_error(input, opts) do
    ExJSON.decode!(input, opts)
    flunk("expected ExJSON.decode!/2 (#{inspect(opts)}) to raise for #{inspect(input)}")
  rescue
    ExJSON.Decoder.UnexpectedEndOfBufferError -> :ok
    ExJSON.Decoder.UnexpectedTokenError -> :ok
  end

  defp to_ordered_pair(map) when is_map(map) do
    sorted = map |> Map.to_list() |> Enum.sort_by(&elem(&1, 0))

    {ex_vals, js_vals} =
      Enum.map(sorted, fn {k, v} ->
        {ev, jv} = to_ordered_pair(v)
        {{k, ev}, {k, jv}}
      end)
      |> Enum.unzip()

    {OrderedObject.new(ex_vals), Jason.OrderedObject.new(js_vals)}
  end

  defp to_ordered_pair(list) when is_list(list) do
    list |> Enum.map(&to_ordered_pair/1) |> Enum.unzip()
  end

  defp to_ordered_pair(scalar), do: {scalar, scalar}

  defp assert_ordered_parity(%OrderedObject{values: v1}, %Jason.OrderedObject{values: v2}) do
    assert length(v1) == length(v2)

    for {{k1, x1}, {k2, x2}} <- Enum.zip(v1, v2) do
      assert k1 == k2
      assert_ordered_parity(x1, x2)
    end
  end

  defp assert_ordered_parity(l1, l2) when is_list(l1) and is_list(l2) do
    assert length(l1) == length(l2)
    for {x1, x2} <- Enum.zip(l1, l2), do: assert_ordered_parity(x1, x2)
  end

  defp assert_ordered_parity(a, b), do: assert(a == b)

  defp assert_decimal_parity(%Decimal{} = a, %Decimal{} = b), do: assert(Decimal.equal?(a, b))

  defp assert_decimal_parity(m1, m2) when is_map(m1) and is_map(m2) do
    assert map_size(m1) == map_size(m2)
    for {k, v1} <- m1, do: assert_decimal_parity(v1, Map.fetch!(m2, k))
  end

  defp assert_decimal_parity(l1, l2) when is_list(l1) and is_list(l2) do
    assert length(l1) == length(l2)
    for {x1, x2} <- Enum.zip(l1, l2), do: assert_decimal_parity(x1, x2)
  end

  defp assert_decimal_parity(a, b), do: assert(a == b)

  defp assert_decode_parity(input) do
    case {ExJSON.decode(input), ReferenceJSON.decode(input)} do
      {{:ok, val}, {:ok, ref_val}} ->
        assert val == ref_val

      {{:error, _}, {:error, _}} ->
        assert_raise_decoder_error(input)

      {ex_res, ref_res} ->
        flunk(
          "parity mismatch for #{inspect(input)}: ExJSON=#{inspect(ex_res)}, reference=#{inspect(ref_res)}"
        )
    end
  end

  defp assert_raise_decoder_error(input) do
    ExJSON.decode!(input)
    flunk("expected ExJSON.decode!/1 to raise for #{inspect(input)}")
  rescue
    ExJSON.Decoder.UnexpectedEndOfBufferError -> :ok
    ExJSON.Decoder.UnexpectedTokenError -> :ok
  end

  defp gen_term(rng, 0), do: gen_scalar(rng)

  defp gen_term(rng, depth) do
    {kind, rng} = :rand.uniform_s(6, rng)

    case kind do
      1 -> gen_object(rng, depth - 1)
      2 -> gen_array(rng, depth - 1)
      _ -> gen_scalar(rng)
    end
  end

  defp gen_object(rng, depth) do
    {count, rng} = :rand.uniform_s(6, rng)

    {pairs, rng} =
      Enum.map_reduce(1..(count - 1)//1, rng, fn _i, r ->
        {key, r} = gen_string(r, 12)
        {val, r} = gen_term(r, depth)
        {{key, val}, r}
      end)

    {Map.new(pairs), rng}
  end

  defp gen_array(rng, depth) do
    {count, rng} = :rand.uniform_s(7, rng)

    Enum.map_reduce(1..(count - 1)//1, rng, fn _i, r ->
      gen_term(r, depth)
    end)
  end

  defp gen_scalar(rng) do
    {kind, rng} = :rand.uniform_s(6, rng)

    case kind do
      1 -> gen_int(rng)
      2 -> gen_float(rng)
      3 -> gen_string(rng, 30)
      4 -> {true, rng}
      5 -> {false, rng}
      6 -> {nil, rng}
    end
  end

  defp gen_int(rng) do
    {mode, rng} = :rand.uniform_s(3, rng)

    case mode do
      1 ->
        pick(@boundary_ints, rng)

      2 ->
        {n, rng} = :rand.uniform_s(512, rng)
        {n - 256, rng}

      3 ->
        {n, rng} = :rand.uniform_s(1_000_000_000_000, rng)
        {n - 500_000_000_000, rng}
    end
  end

  defp gen_float(rng) do
    {mode, rng} = :rand.uniform_s(2, rng)

    case mode do
      1 ->
        pick(@boundary_floats, rng)

      2 ->
        {f, rng} = :rand.uniform_s(rng)
        {sign, rng} = :rand.uniform_s(2, rng)
        val = (f - 0.5) * 1.0e6
        {if(sign == 1, do: val, else: -val), rng}
    end
  end

  defp gen_string(rng, max_parts) do
    {mode, rng} = :rand.uniform_s(4, rng)

    case mode do
      1 ->
        {"", rng}

      2 ->
        {len, rng} = :rand.uniform_s(max_parts, rng)
        {String.duplicate("a", len * 3), rng}

      _ ->
        {len, rng} = :rand.uniform_s(max_parts, rng)

        {parts, rng} =
          Enum.map_reduce(1..len, rng, fn _i, r ->
            pick(@string_alphabet, r)
          end)

        {IO.iodata_to_binary(parts), rng}
    end
  end

  defp pick(list, rng) do
    {idx, rng} = :rand.uniform_s(length(list), rng)
    {Enum.at(list, idx - 1), rng}
  end
end
