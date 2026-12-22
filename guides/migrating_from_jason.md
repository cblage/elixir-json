# Migrating from Jason

`ExJSON` (Hex package `:json`) implements the same Phoenix, Ecto, and `:json_library` interface as `Jason`, plus streaming, deterministic key sorting, and decode guards.

## Dependencies and Configuration

Replace `:jason` with `:json` in `mix.exs`:

```elixir
def deps do
  [
    {:json, "~> 2.0"}
  ]
end
```

Point Phoenix, Plug, or Postgrex to `ExJSON`:

```elixir
# config/config.exs
config :phoenix, :json_library, ExJSON
config :postgrex, :json_library, ExJSON
```

Postgrex reads `:json_library` at compile time, so recompile it after updating your configuration:

```bash
mix deps.clean postgrex --build
```

When `:decimal` (`~> 1.0 or ~> 2.0 or ~> 3.0`) is installed in your application, `ExJSON` enables `Decimal` encoding and `floats: :decimals` decoding automatically.

## API Mapping

| Jason | ExJSON | Notes |
| --- | --- | --- |
| `Jason.encode/1,2`, `encode!/1,2` | `ExJSON.encode/1,2`, `encode!/1,2` | Supports `:escape`, `:maps`, `:pretty`, and `sort_keys: true` |
| `Jason.encode_to_iodata/1,2`, `!` | `ExJSON.encode_to_iodata/1,2`, `!` | Validates UTF-8 on the fly without flattening |
| `Jason.decode/1,2`, `decode!/1,2` | `ExJSON.decode/1,2`, `decode!/1,2` | Supports `:keys`, `:strings`, `:objects`, `:floats`, `:duplicate_keys`, and `:max_depth` |
| `@derive {Jason.Encoder, ...}` | `@derive {ExJSON.Encoder, ...}` | Supports `:only`, `:except`, bare `@derive ExJSON.Encoder`, and `Protocol.derive/3` |
| `defimpl Jason.Encoder` | `defimpl ExJSON.Encoder` | Protocol function is `encode/1` returning `{:ok, iodata}` or `{:error, reason}` |
| `Jason.Formatter` | `ExJSON.Formatter` | `pretty_print/2`, `pretty_print_to_iodata/2`, `minimize/2`, `minimize_to_iodata/2` |
| `Jason.Fragment` | `ExJSON.Fragment` | `new/1` accepts binaries, iodata, or option-aware encoder functions |
| `Jason.OrderedObject` | `ExJSON.OrderedObject` | Preserves key order and implements `Access`, `Enumerable`, and `ExJSON.Encoder` |
| `Jason.Helpers` | `ExJSON.Helpers` | `json_map/1` and `json_map_take/2` compile-time partial object macros |
| `Jason.Sigil` | `ExJSON.Sigil` | `~j` and `~J` with modifiers `a`, `A`, `r`, and `c` |
| `Jason.DecodeError` | `ExJSON.Decoder.UnexpectedTokenError`, `ExJSON.Decoder.UnexpectedEndOfBufferError`, `ExJSON.Decoder.Error` | Syntax errors include byte `position` and a 64-byte UTF-8-safe preview |
| `Jason.EncodeError` | `ExJSON.Encoder.Error` | Carries `error_info` and safe `message/1` formatting |

## Struct Encoding and Protocols

Replace `@derive Jason.Encoder` with `@derive ExJSON.Encoder`:

```elixir
defmodule MyApp.Account do
  @derive {ExJSON.Encoder, only: [:id, :email, :inserted_at]}
  defstruct [:id, :email, :password_hash, :inserted_at]
end
```

`Date`, `Time`, `NaiveDateTime`, `DateTime`, and Elixir 1.17+ `Duration` encode as ISO 8601 strings out of the box, and `Decimal` encodes with `Decimal.to_string(value, :normal)`.
Structs without an explicit or derived `ExJSON.Encoder` implementation raise `Protocol.UndefinedError`, preventing accidental serialization of internal struct fields such as Ecto `:__meta__`.
Non-JSONable fallback terms (PIDs, ports, references, and functions) also raise `Protocol.UndefinedError`.

On Elixir 1.18+, third-party structs that explicitly implement or `@derive JSON.Encoder` encode automatically through `ExJSON` with full `/2` option propagation and UTF-8 validation.
When a struct implements both `ExJSON.Encoder` and `JSON.Encoder`, `ExJSON.Encoder` takes precedence.

## Behavioral Differences to Check

- **Duplicate object keys:** `ExJSON` defaults to last-key-wins (`~S({"a":1,"a":2})` decodes to `%{"a" => 2}`), matching `JSON.parse`, Python `json`, Go `encoding/json`, and `serde_json`.
  Pass `duplicate_keys: :first` if your code depends on `Jason` and OTP `:json` first-key-wins behavior, or `duplicate_keys: :error` to reject objects with duplicate keys.
- **Exception types:** Rescue `ExJSON.Decoder.UnexpectedTokenError`, `ExJSON.Decoder.UnexpectedEndOfBufferError`, or `ExJSON.Decoder.Error` instead of `Jason.DecodeError`, and `ExJSON.Encoder.Error` instead of `Jason.EncodeError`.
  Semantic decode guard failures (`:duplicate_key`, `:max_depth_exceeded`, `:max_buffer_size_exceeded`) raise `ExJSON.Decoder.Error` with the structured tuple in `exception.reason`.
- **Decimal scale preservation:** With `floats: :decimals`, scientific notation such as `0e2`, `-0e2`, and `1e2` preserves its exact `Decimal` exponent and sign.
- **Non-string map keys:** Integer, atom, boolean, and `nil` keys are converted via `Atom.to_string/1`, `Integer.to_string/1`, or `String.Chars.to_string/1` and emitted as quoted RFC 8259 strings.
  Pass `maps: :strict` when you want collisions such as `%{:a => 1, "a" => 2}` to return `{:error, {:duplicate_key, "a"}}`.

## Upgrading from `json` 1.x

`json` 2.0.0 includes four breaking changes from the 1.4.x series:

1. Public modules moved from `JSON.*` to `ExJSON.*` (`ExJSON`, `ExJSON.Encoder`, `ExJSON.Decoder`, `ExJSON.Parser`, `ExJSON.Logger`) so the library does not collide with Elixir 1.18+ standard library `JSON`.
2. The minimum Elixir version is `~> 1.15`, and legacy Elixir 0.13 `HashDict` and `Record` encoder implementations were removed.
3. Calendar structs (`Date`, `Time`, `NaiveDateTime`, `DateTime`, `Duration`) and `Decimal` encode as JSON strings instead of maps of internal struct fields.
4. Structs without `ExJSON.Encoder` (or `JSON.Encoder` on Elixir 1.18+) and non-JSONable terms raise `Protocol.UndefinedError`.

## Benchmark Comparison (`ExJSON` vs `Jason`)

Representative results from the 11-fixture Benchee suite (`BENCH_INPUTS=all BENCH_WARMUP=1 BENCH_TIME=2 BENCH_MEMORY_TIME=1`) and `bench/options.exs` on macOS, Apple M3 Max, Elixir 1.20.5, Erlang/OTP 29.2 JIT:

| Workload | Input | ExJSON | Jason | ExJSON mem | Jason mem |
| --- | --- | ---: | ---: | ---: | ---: |
| `decode!/1` (avg) | Blockchain | 36.58 μs | 78.27 μs | 27.74 KB | 51.63 KB |
| `decode!/1` (avg) | Canada | 10.13 ms | 26.03 ms | 7.65 MB | 11.04 MB |
| `decode!/1` (avg) | Giphy | 639.86 μs | 1,010.12 μs | 365.29 KB | 690.55 KB |
| `decode!/1` (avg) | GovTrack | 16.89 ms | 31.26 ms | 6.73 MB | 11.69 MB |
| `decode!/1` (avg) | Pokedex | 181.12 μs | 427.65 μs | 223.23 KB | 390.03 KB |
| `encode!/1` (avg) | GovTrack | 13.06 ms | 33.46 ms | 11.89 MB | 18.90 MB |
| `encode!/1` (avg) | Pokedex | 205.57 μs | 532.97 μs | 358.69 KB | 659.05 KB |
| `encode_to_iodata!/1` (avg) | Pokedex | 116.87 μs | 365.75 μs | 358.60 KB | 658.96 KB |
| `Formatter.pretty_print` (median) | Pokedex | 553 μs | 3,828 μs | — | — |
| `encode!` `pretty: true` (median) | Pokedex | 267 μs | 5,271 μs | — | — |
| `encode!` `maps: :strict` (median) | Pokedex | 255 μs | 981 μs | — | — |

See [README.md](../README.md#benchmarks) for the full 11-input and 16-workload tables, and [Migrating from Elixir Stdlib JSON](migrating_from_stdlib_json.md) if you are migrating from Elixir 1.18+ `JSON`.
