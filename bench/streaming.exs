defmodule ExJSON.StreamingBench do
  @rounds 9
  @warmup 3

  def run do
    IO.puts(
      "Running ExJSON.Stream workloads " <>
        "(warmup=#{@warmup}, rounds=#{@rounds}, GC-normalized medians)\n"
    )

    IO.puts("| Workload | Median | Throughput |")
    IO.puts("| --- | ---: | ---: |")

    for {name, bytes, fun, correct?} <- build_workloads() do
      if not correct?.(Enum.to_list(fun.())), do: raise("Wrong result: #{name}")

      us = measure(fn -> Enum.count(fun.()) end)
      mb_per_s = bytes / us * 1_000_000 / 1_048_576
      IO.puts(:io_lib.format("| ~ts | ~.2f ms | ~.1f MB/s |", [name, us / 1_000, mb_per_s]))
    end
  end

  defp build_workloads do
    items =
      for i <- 1..5_000 do
        %{
          "id" => i,
          "name" => "user_#{i}",
          "active" => rem(i, 2) == 0,
          "tags" => ["alpha", "beta", "gamma"],
          "score" => i * 1.25
        }
      end

    ndjson = items |> Enum.map(&[ExJSON.encode!(&1), "\n"]) |> IO.iodata_to_binary()
    chunks = chunks(ndjson, 65_536)
    size = byte_size(ndjson)
    rows = "5,000 rows, #{round(size / 1024)} KB"

    pokedex = "data/pokedex.json" |> Path.expand(__DIR__) |> File.read!()
    pokedex_chunks = chunks(pokedex, 4_096)
    pokedex_size = byte_size(pokedex)

    encoded? = fn records -> Enum.map(records, &Jason.decode!/1) == items end
    decoded? = &(&1 == items)

    [
      {
        "`Stream.decode!` `pokedex.json` (#{round(pokedex_size / 1024)} KB, 4 KiB chunks)",
        pokedex_size,
        fn -> ExJSON.Stream.decode!(pokedex_chunks) end,
        &(&1 == [Jason.decode!(pokedex)])
      },
      {
        "`Stream.encode_to_iodata!` NDJSON (#{rows})",
        size,
        fn -> ExJSON.Stream.encode_to_iodata!(items) end,
        encoded?
      },
      {
        "`Stream.encode!` NDJSON (#{rows})",
        size,
        fn -> ExJSON.Stream.encode!(items) end,
        encoded?
      },
      {
        "`Stream.encode!` `sort_keys: true` NDJSON (5,000 rows)",
        size,
        fn -> ExJSON.Stream.encode!(items, sort_keys: true) end,
        encoded?
      },
      {
        "`Stream.decode!` 64 KiB chunks (#{rows})",
        size,
        fn -> ExJSON.Stream.decode!(chunks) end,
        decoded?
      },
      {
        "`Stream.decode!` 64 KiB chunks (`max_buffer_size: 4096`)",
        size,
        fn -> ExJSON.Stream.decode!(chunks, max_buffer_size: 4_096) end,
        decoded?
      },
      {
        "`Stream.decode_many!` NDJSON (#{rows})",
        size,
        fn -> ExJSON.Stream.decode_many!(ndjson) end,
        decoded?
      }
    ]
  end

  defp chunks(bin, size) when byte_size(bin) <= size, do: [bin]

  defp chunks(bin, size) do
    {chunk, rest} = :erlang.split_binary(bin, size)
    [chunk | chunks(rest, size)]
  end

  # The median time in μs of one call after a garbage collection.
  defp measure(fun) do
    for _ <- 1..@warmup, do: fun.()

    samples =
      for _ <- 1..@rounds do
        :erlang.garbage_collect()
        {elapsed, _} = :timer.tc(fun)
        elapsed
      end

    samples |> Enum.sort() |> Enum.at(div(@rounds, 2))
  end
end

ExJSON.StreamingBench.run()
