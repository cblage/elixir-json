all_inputs = [
  {"UTF-8 unescaped", "utf-8-unescaped"},
  {"UTF-8 escaped", "utf-8-escaped"},
  {"Blockchain", "blockchain"},
  {"Canada", "canada"},
  {"GitHub", "github"},
  {"Pokedex", "pokedex"},
  {"JSON Generator", "json-generator"},
  {"JSON Generator (Pretty)", "json-generator-pretty"},
  {"Giphy", "giphy"},
  {"GovTrack", "govtrack"},
  {"Issue 90", "issue-90"}
]

default_slugs = ["utf-8-unescaped", "utf-8-escaped", "blockchain", "github", "pokedex"]

selected_inputs =
  case System.get_env("BENCH_INPUTS") do
    nil ->
      Enum.filter(all_inputs, fn {_name, slug} -> slug in default_slugs end)

    "all" ->
      all_inputs

    raw ->
      wanted =
        raw
        |> String.split(",", trim: true)
        |> Enum.map(&String.trim/1)
        |> MapSet.new()

      Enum.filter(all_inputs, fn {name, slug} ->
        MapSet.member?(wanted, slug) or MapSet.member?(wanted, String.downcase(name))
      end)
  end

if selected_inputs == [] do
  Mix.raise("No benchmark inputs matched BENCH_INPUTS=#{inspect(System.get_env("BENCH_INPUTS"))}")
end

inputs =
  for {name, slug} <- selected_inputs, into: %{} do
    raw =
      "data/#{slug}.json"
      |> Path.expand(__DIR__)
      |> File.read!()

    {name, raw}
  end

parse_float = fn env, default ->
  case System.get_env(env) do
    nil -> default
    val -> String.to_float(if String.contains?(val, "."), do: val, else: val <> ".0")
  end
end

parse_int = fn env, default ->
  case System.get_env(env) do
    nil -> default
    val -> String.to_integer(val)
  end
end

iodata_mode? = System.get_env("BENCH_IODATA") in ["1", "true"]

encode_jobs =
  if iodata_mode? do
    %{
      "ExJSON" => &ExJSON.encode_to_iodata!/1,
      "Jason" => &Jason.encode_to_iodata!/1
    }
    |> then(fn jobs ->
      if Code.ensure_loaded?(JSON) and function_exported?(JSON, :encode_to_iodata!, 1) do
        Map.put(jobs, "Stdlib JSON", &JSON.encode_to_iodata!/1)
      else
        jobs
      end
    end)
  else
    %{
      "ExJSON" => &ExJSON.encode!/1,
      "Jason" => &Jason.encode!/1
    }
    |> then(fn jobs ->
      if Code.ensure_loaded?(JSON) and function_exported?(JSON, :encode!, 1) do
        Map.put(jobs, "Stdlib JSON", &JSON.encode!/1)
      else
        jobs
      end
    end)
  end

Benchee.run(
  encode_jobs,
  inputs: inputs,
  before_scenario: fn raw ->
    decoded = Jason.decode!(raw)
    :erlang.garbage_collect()
    decoded
  end,
  after_scenario: fn _ -> :erlang.garbage_collect() end,
  parallel: parse_int.("BENCH_PARALLEL", 1),
  warmup: parse_float.("BENCH_WARMUP", 1.0),
  time: parse_float.("BENCH_TIME", 3.0),
  memory_time: parse_float.("BENCH_MEMORY_TIME", 1.0),
  formatters: [Benchee.Formatters.Console]
)
