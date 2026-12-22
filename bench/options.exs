defmodule ExJSON.OptionsBench do
  require ExJSON.Helpers
  require Jason.Helpers

  @default_rounds 9
  @default_warmup 2
  @target_sample_us 25_000

  def run do
    rounds = parse_int("BENCH_ROUNDS", @default_rounds, 1)
    warmup = parse_int("BENCH_WARMUP", @default_warmup, 0)
    filter = parse_filter(System.get_env("BENCH_FILTER"))

    workloads =
      build_workloads()
      |> filter_workloads(filter)

    if workloads == [] do
      Mix.raise("No workloads matched BENCH_FILTER=#{inspect(System.get_env("BENCH_FILTER"))}")
    end

    IO.puts(
      "Running #{length(workloads)} options/structs/formatter workloads " <>
        "(warmup=#{warmup}, rounds=#{rounds}, interleaved GC-normalized medians)\n"
    )

    IO.puts("| Workload | ExJSON median | Jason median | Speedup |")
    IO.puts("| --- | ---: | ---: | ---: |")

    for {name, ex_fun, js_fun, check_fun} <- workloads do
      check_fun.(ex_fun.(), js_fun.())
      iters = calibrate_iters(ex_fun, js_fun)
      {ex_med, js_med} = measure_interleaved(ex_fun, js_fun, iters, warmup, rounds)
      speedup = js_med / ex_med

      IO.puts(
        "| #{name} | #{format_us(ex_med)} | #{format_us(js_med)} | #{:io_lib.format("~.2fx", [speedup])} |"
      )
    end
  end

  defp build_workloads do
    pokedex_raw = read_fixture("pokedex")
    giphy_raw = read_fixture("giphy")
    pretty_raw = read_fixture("json-generator-pretty")
    utf8_raw = read_fixture("utf-8-unescaped")

    pokedex_map = Jason.decode!(pokedex_raw)
    giphy_map = Jason.decode!(giphy_raw)
    utf8_map = Jason.decode!(utf8_raw)

    # Ensure atoms exist in the atom table before timing keys: :atoms!
    _ = Jason.decode!(pokedex_raw, keys: :atoms)
    _ = Jason.decode!(giphy_raw, keys: :atoms)

    dt = ~U[2026-12-21 14:30:05.123456Z]
    dec = Decimal.new("12345.6789")

    records =
      for i <- 1..500 do
        %{
          id: i,
          name: "user_#{i}",
          created_at: dt,
          balance: dec,
          active: rem(i, 2) == 0,
          tags: ["alpha", "beta", "gamma"]
        }
      end

    pairs_list =
      for r <- records do
        [
          {"id", r.id},
          {"name", r.name},
          {"created_at", r.created_at},
          {"balance", r.balance},
          {"active", r.active},
          {"tags", r.tags}
        ]
      end

    ex_ordered = Enum.map(pairs_list, &ExJSON.OrderedObject.new/1)
    js_ordered = Enum.map(pairs_list, &Jason.OrderedObject.new/1)

    [
      {
        "`Formatter.pretty_print` (`Pokedex`)",
        fn -> ExJSON.Formatter.pretty_print(pokedex_raw) end,
        fn -> Jason.Formatter.pretty_print(pokedex_raw) end,
        &assert_equal!/2
      },
      {
        "`encode!` `pretty: true` (`Pokedex`)",
        fn -> ExJSON.encode!(pokedex_map, pretty: true) end,
        fn -> Jason.encode!(pokedex_map, pretty: true) end,
        &assert_json_equal!/2
      },
      {
        "`Formatter.minimize` (`JSON Generator Pretty`)",
        fn -> ExJSON.Formatter.minimize(pretty_raw) end,
        fn -> Jason.Formatter.minimize(pretty_raw) end,
        &assert_equal!/2
      },
      {
        "`encode!` `maps: :strict` (`Pokedex`)",
        fn -> ExJSON.encode!(pokedex_map, maps: :strict) end,
        fn -> Jason.encode!(pokedex_map, maps: :strict) end,
        &assert_json_equal!/2
      },
      {
        "`encode!` `escape: :javascript_safe` (`Giphy`)",
        fn -> ExJSON.encode!(giphy_map, escape: :javascript_safe) end,
        fn -> Jason.encode!(giphy_map, escape: :javascript_safe) end,
        &assert_json_equal!/2
      },
      {
        "`decode!` `objects: :ordered_objects` (`Pokedex`)",
        fn -> ExJSON.decode!(pokedex_raw, objects: :ordered_objects) end,
        fn -> Jason.decode!(pokedex_raw, objects: :ordered_objects) end,
        &assert_ordered_equal!/2
      },
      {
        "`decode!` `floats: :decimals` (`Pokedex`)",
        fn -> ExJSON.decode!(pokedex_raw, floats: :decimals) end,
        fn -> Jason.decode!(pokedex_raw, floats: :decimals) end,
        &assert_decimal_equal!/2
      },
      {
        "`decode!` `keys: :atoms!` (`Pokedex`)",
        fn -> ExJSON.decode!(pokedex_raw, keys: :atoms!) end,
        fn -> Jason.decode!(pokedex_raw, keys: :atoms!) end,
        &assert_equal!/2
      },
      {
        "`decode!` `strings: :copy` (`Giphy`)",
        fn -> ExJSON.decode!(giphy_raw, strings: :copy) end,
        fn -> Jason.decode!(giphy_raw, strings: :copy) end,
        &assert_equal!/2
      },
      {
        "`decode!` `keys: :atoms!` (`Giphy`)",
        fn -> ExJSON.decode!(giphy_raw, keys: :atoms!) end,
        fn -> Jason.decode!(giphy_raw, keys: :atoms!) end,
        &assert_equal!/2
      },
      {
        "`encode!` maps with `DateTime` + `Decimal` (x500)",
        fn -> ExJSON.encode!(records) end,
        fn -> Jason.encode!(records) end,
        &assert_json_equal!/2
      },
      {
        "`encode!` `OrderedObject` (x500)",
        fn -> ExJSON.encode!(ex_ordered) end,
        fn -> Jason.encode!(js_ordered) end,
        &assert_equal!/2
      },
      {
        "`encode!` `escape: :html_safe` (`Giphy`)",
        fn -> ExJSON.encode!(giphy_map, escape: :html_safe) end,
        fn -> Jason.encode!(giphy_map, escape: :html_safe) end,
        &assert_json_equal!/2
      },
      {
        "`encode!` `escape: :unicode_safe` (`UTF-8`)",
        fn -> ExJSON.encode!(utf8_map, escape: :unicode_safe) end,
        fn -> Jason.encode!(utf8_map, escape: :unicode_safe) end,
        &assert_json_equal!/2
      },
      {
        "`encode!` `OrderedObject` `maps: :strict` (x500)",
        fn -> ExJSON.encode!(ex_ordered, maps: :strict) end,
        fn -> Jason.encode!(js_ordered, maps: :strict) end,
        &assert_equal!/2
      },
      {
        "`encode!` `Helpers.json_map_take` (x500)",
        fn ->
          Enum.map(records, fn r ->
            ExJSON.Helpers.json_map_take(r, [:id, :name, :created_at, :balance, :active, :tags])
          end)
          |> ExJSON.encode!()
        end,
        fn ->
          Enum.map(records, fn r ->
            Jason.Helpers.json_map_take(r, [:id, :name, :created_at, :balance, :active, :tags])
          end)
          |> Jason.encode!()
        end,
        &assert_equal!/2
      }
    ]
  end

  defp calibrate_iters(ex_fun, js_fun) do
    :erlang.garbage_collect()
    {t1, _} = :timer.tc(ex_fun)
    :erlang.garbage_collect()
    {t2, _} = :timer.tc(js_fun)
    min_t = max(min(t1, t2), 1)
    max(div(@target_sample_us, min_t), 1)
  end

  defp measure_interleaved(ex_fun, js_fun, iters, warmup, rounds) do
    for _ <- 1..warmup//1 do
      run_n(ex_fun, iters)
      run_n(js_fun, iters)
    end

    {ex_samples, js_samples} =
      Enum.reduce(1..rounds//1, {[], []}, fn round, {ex_acc, js_acc} ->
        if rem(round, 2) == 1 do
          t_ex = time_n(ex_fun, iters)
          t_js = time_n(js_fun, iters)
          {[t_ex | ex_acc], [t_js | js_acc]}
        else
          t_js = time_n(js_fun, iters)
          t_ex = time_n(ex_fun, iters)
          {[t_ex | ex_acc], [t_js | js_acc]}
        end
      end)

    {median(ex_samples), median(js_samples)}
  end

  defp time_n(fun, iters) do
    :erlang.garbage_collect()
    {elapsed, _} = :timer.tc(fn -> run_n(fun, iters) end)
    elapsed / iters
  end

  defp run_n(fun, 1), do: fun.()

  defp run_n(fun, n) do
    fun.()
    run_n(fun, n - 1)
  end

  defp median(samples) do
    sorted = Enum.sort(samples)
    len = length(sorted)
    mid = div(len, 2)

    if rem(len, 2) == 1 do
      Enum.at(sorted, mid)
    else
      (Enum.at(sorted, mid - 1) + Enum.at(sorted, mid)) / 2
    end
  end

  defp format_us(us) do
    whole = round(us)

    if whole >= 1_000 do
      whole
      |> Integer.to_string()
      |> String.reverse()
      |> String.graphemes()
      |> Enum.chunk_every(3)
      |> Enum.map_join(",", &Enum.join/1)
      |> String.reverse()
      |> Kernel.<>(" μs")
    else
      "#{whole} μs"
    end
  end

  defp read_fixture(slug) do
    "data/#{slug}.json"
    |> Path.expand(__DIR__)
    |> File.read!()
  end

  defp parse_int(env, default, min) do
    val =
      case System.get_env(env) do
        nil -> default
        raw -> String.to_integer(raw)
      end

    if val < min do
      Mix.raise("#{env} must be >= #{min}, got: #{val}")
    end

    val
  end

  defp parse_filter(nil), do: nil

  defp parse_filter(raw) do
    raw
    |> String.split(",", trim: true)
    |> Enum.map(&(&1 |> String.trim() |> String.downcase()))
  end

  defp filter_workloads(workloads, nil), do: workloads

  defp filter_workloads(workloads, needles) do
    Enum.filter(workloads, fn {name, _, _, _} ->
      down = String.downcase(name)
      Enum.any?(needles, &String.contains?(down, &1))
    end)
  end

  defp assert_equal!(a, b) do
    if a != b, do: raise("Output mismatch between ExJSON and Jason")
  end

  defp assert_json_equal!(a, b) do
    if ExJSON.decode!(a) != ExJSON.decode!(b) do
      raise("Decoded JSON mismatch between ExJSON and Jason")
    end
  end

  defp assert_ordered_equal!(%ExJSON.OrderedObject{values: v1}, %Jason.OrderedObject{values: v2}) do
    if length(v1) != length(v2), do: raise("OrderedObject length mismatch")

    for {{k1, x1}, {k2, x2}} <- Enum.zip(v1, v2) do
      if k1 != k2, do: raise("OrderedObject key mismatch: #{inspect(k1)} != #{inspect(k2)}")
      assert_ordered_equal!(x1, x2)
    end
  end

  defp assert_ordered_equal!(l1, l2) when is_list(l1) and is_list(l2) do
    if length(l1) != length(l2), do: raise("List length mismatch")
    Enum.zip_with(l1, l2, &assert_ordered_equal!/2)
  end

  defp assert_ordered_equal!(a, b), do: assert_equal!(a, b)

  defp assert_decimal_equal!(%Decimal{} = a, %Decimal{} = b) do
    unless Decimal.equal?(a, b), do: raise("Decimal mismatch: #{inspect(a)} != #{inspect(b)}")
  end

  defp assert_decimal_equal!(m1, m2) when is_map(m1) and is_map(m2) do
    if map_size(m1) != map_size(m2), do: raise("Map size mismatch")

    for {k, v1} <- m1 do
      assert_decimal_equal!(v1, Map.fetch!(m2, k))
    end
  end

  defp assert_decimal_equal!(l1, l2) when is_list(l1) and is_list(l2) do
    if length(l1) != length(l2), do: raise("List length mismatch")
    Enum.zip_with(l1, l2, &assert_decimal_equal!/2)
  end

  defp assert_decimal_equal!(a, b), do: assert_equal!(a, b)
end

ExJSON.OptionsBench.run()
