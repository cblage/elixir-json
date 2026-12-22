# Migrating from Elixir Stdlib JSON

Elixir 1.18 introduced the built-in `JSON` module backed by Erlang/OTP `:json`.
`ExJSON` (Hex package `:json`) works on Elixir 1.15+ (OTP 26 through 29), bridges existing `JSON.Encoder` structs on Elixir 1.18+, and adds higher throughput, lower structured encode memory, `/2` encode and decode options, formatting, and streaming.

## Dependencies and Configuration

Add `:json` to `deps` in `mix.exs`:

```elixir
def deps do
  [
    {:json, "~> 2.0"}
  ]
end
```

Configure Phoenix, Plug, or Postgrex to use `ExJSON`:

```elixir
# config/config.exs
config :phoenix, :json_library, ExJSON
config :postgrex, :json_library, ExJSON
```

Postgrex reads `:json_library` at compile time, so recompile it after updating your configuration:

```bash
mix deps.clean postgrex --build
```

When `:decimal` (`~> 1.0 or ~> 2.0 or ~> 3.0`) is present, `ExJSON` enables `Decimal` encoding and `floats: :decimals` decoding automatically.

## API Mapping

| Elixir Stdlib `JSON` | `ExJSON` | Notes |
| --- | --- | --- |
| `JSON.decode/1` | `ExJSON.decode/1,2` | Adds `:keys`, `:strings`, `:objects`, `:floats`, `:duplicate_keys`, and `:max_depth` |
| `JSON.decode!/1` | `ExJSON.decode!/1,2` | Raises `UnexpectedTokenError`, `UnexpectedEndOfBufferError`, or `ExJSON.Decoder.Error` |
| `JSON.decode/3` | `ExJSON.decode/2` or `ExJSON.Stream.decode/2` | Replaces manual callback decoders for keys, ordered objects, decimals, and chunked streams |
| `JSON.encode!/1` | `ExJSON.encode!/1,2` | Adds non-bang `ExJSON.encode/1,2` plus `:escape`, `:maps`, `:pretty`, and `:sort_keys` |
| `JSON.encode_to_iodata!/1` | `ExJSON.encode_to_iodata!/1,2` | Adds non-bang `ExJSON.encode_to_iodata/1,2` and validates UTF-8 without flattening |
| `JSON.encode!/2` (custom encoder fun) | `ExJSON.Encoder` protocol or `ExJSON.Fragment.new/1` | Encodes custom types or pre-encoded JSON fragments |
| `@derive JSON.Encoder` / `defimpl JSON.Encoder` | Works as-is on Elixir 1.18+, or `@derive ExJSON.Encoder` | Migrate hot structs to `@derive ExJSON.Encoder` for compile-time static key encoding |
| `JSON.DecodeError` | `ExJSON.Decoder.UnexpectedTokenError`, `ExJSON.Decoder.UnexpectedEndOfBufferError`, `ExJSON.Decoder.Error` | Includes byte `position`, 64-byte UTF-8-safe preview, and structured `:reason` on guard errors |

## Incremental Migration with `JSON.Encoder` Interop

On Elixir 1.18+, you do not need to rewrite existing `@derive JSON.Encoder` or `defimpl JSON.Encoder` definitions to switch your application to `ExJSON`.
`ExJSON`'s `Any` fallback encoder automatically detects structs that explicitly implement or derive stdlib `JSON.Encoder`, encodes them through `JSON.Encoder.encode/2`, propagates `/2` options (`:escape`, `:maps`, `:pretty`, `:sort_keys`), and validates UTF-8 output.

Structs that implement neither `ExJSON.Encoder` nor `JSON.Encoder` still raise `Protocol.UndefinedError`.
When a struct implements both protocols, `ExJSON.Encoder` takes precedence, so you can migrate hot structs to `@derive {ExJSON.Encoder, only: [...]}` one module at a time to get compile-time key encoding and zero-flatten iodata fast paths.

## Behavioral Differences to Check

- **Duplicate object keys:** Stdlib `JSON.decode!/1` keeps the first key (`~S({"a":1,"a":2})` decodes to `%{"a" => 1}`).
  `ExJSON` defaults to last-key-wins (`%{"a" => 2}`), matching `JSON.parse`, Python `json`, Go `encoding/json`, and `serde_json`.
  Pass `duplicate_keys: :first` for stdlib `JSON` parity, or `duplicate_keys: :error` to reject duplicate keys.
- **Error tuples and exceptions:** Stdlib `JSON.decode/1` returns `{:error, {:unexpected_end, offset}}`, `{:error, {:invalid_byte, offset, byte}}`, or `{:error, {:unexpected_sequence, offset, bytes}}`, and `JSON.decode!/1` raises `JSON.DecodeError`.
  `ExJSON.decode/1,2` returns `{:error, :unexpected_end_of_buffer}`, `{:error, {:unexpected_token, token}}`, or `{:error, {:duplicate_key | :max_depth_exceeded, detail}}`, and `ExJSON.decode!/1,2` raises `ExJSON.Decoder.UnexpectedEndOfBufferError`, `ExJSON.Decoder.UnexpectedTokenError` (with byte `position`), or `ExJSON.Decoder.Error` (with `:reason`).
- **Non-bang encoding:** Stdlib `JSON` provides only `encode!/1,2` and `encode_to_iodata!/1,2`.
  `ExJSON` provides both bang and `{:ok, value} | {:error, reason}` tuple variants (`ExJSON.encode/1,2` and `ExJSON.encode_to_iodata/1,2`).
- **Keyword lists:** Stdlib `JSON.encode!([a: 1])` raises `Protocol.UndefinedError` for `Tuple`.
  `ExJSON` encodes non-empty keyword lists as JSON objects (`~S({"a":1})`).
- **Additional built-in modules:** `ExJSON` includes `ExJSON.Stream` (chunked and NDJSON encoding/decoding with `:max_depth` and `:max_buffer_size`), `ExJSON.Formatter`, `ExJSON.OrderedObject`, `ExJSON.Fragment`, `ExJSON.Helpers`, and `ExJSON.Sigil`.

## Benchmark Comparison (`ExJSON` vs Stdlib `JSON`)

Representative results from the 11-fixture Benchee suite (`BENCH_INPUTS=all BENCH_WARMUP=1 BENCH_TIME=2 BENCH_MEMORY_TIME=1`) on macOS, Apple M3 Max, Elixir 1.20.5, Erlang/OTP 29.2 JIT:

| Workload | Input | ExJSON avg | Stdlib JSON avg | ExJSON mem | Stdlib JSON mem |
| --- | --- | ---: | ---: | ---: | ---: |
| `decode!/1` | Blockchain | 36.58 μs | 56.69 μs | 27.74 KB | 36.37 KB |
| `decode!/1` | Canada | 10.13 ms | 17.80 ms | 7.65 MB | 9.79 MB |
| `decode!/1` | Giphy | 639.86 μs | 770.87 μs | 365.29 KB | 384.94 KB |
| `decode!/1` | GovTrack | 16.89 ms | 25.22 ms | 6.73 MB | 7.68 MB |
| `decode!/1` | Pokedex | 181.12 μs | 297.01 μs | 223.23 KB | 280.73 KB |
| `decode!/1` | UTF-8 escaped | 79.21 μs | 125.67 μs | 52.19 KB | 0.56 KB |
| `encode!/1` | Blockchain | 24.13 μs | 34.06 μs | 46.41 KB | 81.04 KB |
| `encode!/1` | Giphy | 274.27 μs | 433.14 μs | 459.07 KB | 852.73 KB |
| `encode!/1` | GovTrack | 13.06 ms | 20.57 ms | 11.89 MB | 18.68 MB |
| `encode!/1` | Pokedex | 205.57 μs | 332.15 μs | 358.69 KB | 649.82 KB |
| `encode_to_iodata!/1` | Pokedex | 116.87 μs | 190.58 μs | 358.60 KB | 649.73 KB |
| `encode_to_iodata!/1` | JSON Generator | 150.08 μs | 284.81 μs | 417.05 KB | 769.60 KB |

See [README.md](../README.md#benchmarks) for all 11 inputs across `decode!/1`, `encode!/1`, and `encode_to_iodata!/1`, and [Migrating from Jason](migrating_from_jason.md) if your codebase also uses `Jason`.
