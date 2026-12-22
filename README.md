# ExJSON

[![CI](https://github.com/cblage/elixir-json/actions/workflows/ci.yml/badge.svg?branch=main)](https://github.com/cblage/elixir-json/actions/workflows/ci.yml)
[![Hex.pm](https://img.shields.io/hexpm/v/json.svg?style=flat-square)](https://hex.pm/packages/json)
[![HexDocs](https://img.shields.io/badge/hex-docs-lightgreen.svg?style=flat-square)](https://hexdocs.pm/json)
[![Downloads](https://img.shields.io/hexpm/dt/json.svg?style=flat-square)](https://hex.pm/packages/json)

`ExJSON` (Hex package `:json`) is a pure Elixir JSON encoder and decoder compliant with RFC 8259, ECMA-404, and the 318-file `nst/JSONTestSuite` parsing corpus.
It supports Elixir 1.15+ (OTP 26 through 29), works as a drop-in `:json_library` for Phoenix and Ecto, and beats both Elixir's built-in `JSON` module and `Jason` on decode speed, encode speed, and structured encode memory in the [benchmarks](#benchmarks) below (lists of floats encode with equal memory, and to iodata at equal speed).

## Installation

Add `:json` to `deps` in `mix.exs`:

```elixir
def deps do
  [
    {:json, "~> 2.0"}
  ]
end
```

If your application uses `Decimal`, `ExJSON` automatically enables `Decimal` encoding and `floats: :decimals` decoding when `:decimal` (`~> 1.0 or ~> 2.0 or ~> 3.0`) is present.

## Quick Start

```elixir
# Encode to binary or iodata
{:ok, json} = ExJSON.encode(%{user: "Ada", active: true, score: 42})
# {:ok, ~S({"active":true,"score":42,"user":"Ada"})}

iodata = ExJSON.encode_to_iodata!(%{user: "Ada"})
# Preferred for sockets, Plug responses, and file writes

# Decode binaries or charlists
{:ok, %{"user" => "Ada"}} = ExJSON.decode(~S({"user":"Ada"}))
%{user: "Ada"} = ExJSON.decode!(~S({"user":"Ada"}), keys: :atoms!)
```

`ExJSON` decodes duplicate object keys using last-key-wins semantics (`~S({"a":1,"a":2})` decodes to `%{"a" => 2}`).
Invalid JSON raises `ExJSON.Decoder.UnexpectedTokenError` or `ExJSON.Decoder.UnexpectedEndOfBufferError` with the byte `position` and a 64-byte UTF-8-safe preview snippet.

## Phoenix and Ecto Integration

Configure Phoenix, Plug, or Postgrex to use `ExJSON`:

```elixir
# config/config.exs
config :phoenix, :json_library, ExJSON
config :postgrex, :json_library, ExJSON
```

If you use Postgrex, recompile it after updating `:json_library` because Postgrex reads that setting at compile time:

```bash
mix deps.clean postgrex --build
```

Use `@derive ExJSON.Encoder` on structs and Ecto schemas to exclude `:__struct__` and private fields while pre-encoding static keys at compile time:

```elixir
defmodule MyApp.User do
  @derive {ExJSON.Encoder, only: [:id, :name, :inserted_at]}
  defstruct [:id, :name, :password_hash, :inserted_at]
end
```

You can also use `@derive {ExJSON.Encoder, except: [:__meta__, :password_hash]}`, `@derive ExJSON.Encoder` (all fields except `:__struct__`), or `Protocol.derive(ExJSON.Encoder, ThirdPartyStruct, only: [:id])`.
`Date`, `Time`, `NaiveDateTime`, `DateTime`, and Elixir 1.17+ `Duration` encode as ISO 8601 JSON strings out of the box, and `Decimal` encodes with `Decimal.to_string(value, :normal)`.
On Elixir 1.18+, third-party structs that explicitly implement or `@derive JSON.Encoder` automatically encode through `ExJSON` while structs implementing neither protocol still raise `Protocol.UndefinedError`.

## Options

### Encoding (`encode/2`, `encode!/2`, `encode_to_iodata/2`, `encode_to_iodata!/2`)

- `:escape` controls string escaping:
  - `:json` (default): RFC 8259 escaping (`"`, `\`, and `0x00..0x1F`).
  - `:html_safe`: also escapes `/` (`\/`), `<` (`\u003C`), `U+2028`, and `U+2029` for safe embedding inside HTML `<script>` tags.
  - `:javascript_safe` (alias `:javascript`): also escapes `U+2028` and `U+2029`.
  - `:unicode_safe` (alias `:unicode`): escapes all non-ASCII code points as uppercase `\uXXXX` and UTF-16 surrogate pairs.
- `:maps` controls duplicate key handling:
  - `:naive` (default): skips duplicate key checks.
  - `:strict`: returns `{:error, {:duplicate_key, key}}` (or raises `ExJSON.Encoder.Error`) when two keys encode to the same JSON key, such as `%{:foo => 1, "foo" => 2}` or `[a: 1, a: 2]`.
- `:pretty` controls pretty printing: `false` (default), `true`, or a keyword list accepted by `ExJSON.Formatter`.
- `:sort_keys` controls deterministic key ordering: `false` (default) or `true` to sort map and keyword-list keys in ascending lexicographical byte order (ideal for HMAC signatures, cache keys, hashing, and snapshots) while preserving explicit `ExJSON.OrderedObject`, `@derive`, and `ExJSON.Helpers` order.

Passing `[]` (or using the `/1` functions) routes straight to the zero-overhead SWAR fast paths.

### Decoding (`decode/2`, `decode!/2`)

- `:keys` controls object key conversion:
  - `:strings` (default): binary keys.
  - `:copy`: copies object keys via `:binary.copy/1` while leaving string values as sub-binary references.
  - `:atoms`: converts keys via `:erlang.binary_to_atom/2` (do not use on untrusted input).
  - `:atoms!`: converts keys via `:erlang.binary_to_existing_atom/2` (raises `ArgumentError` if an atom does not exist).
  - `(String.t() -> term())`: custom 1-arity transform function applied left-to-right.
- `:strings` controls binary allocation:
  - `:reference` (default): sub-binary references into the source payload.
  - `:copy`: copies decoded strings via `:binary.copy/1` so long-lived processes or ETS tables do not retain large source binaries.
- `:objects` controls object representation: `:maps` (default) or `:ordered_objects` (`ExJSON.OrderedObject`).
- `:floats` controls float parsing: `:native` (default IEEE 754 binary64 floats) or `:decimals` (`Decimal` structs when `:decimal` is loaded).
- `:duplicate_keys` controls duplicate object key handling: `:last` (default, last-key-wins), `:first` (first-key-wins, matching `Jason` and OTP `:json`), or `:error` (rejects objects containing duplicate keys with `{:error, {:duplicate_key, key}}` or `ExJSON.Decoder.Error`).
- `:max_depth` controls container nesting protection: `:infinity` (default) or a positive integer capping `{}`/`[]` nesting depth in `O(1)` time (`{:error, {:max_depth_exceeded, limit}}` or `ExJSON.Decoder.Error`).

## Additional Modules

- `ExJSON.Stream`: lazy chunked streaming and NDJSON / concatenated JSON decoding (`decode/2`, `decode!/2`, `decode_many/2`, `decode_many!/2`) with 7-byte SWAR framing, incremental `:max_depth` and `:max_buffer_size` DoS guards, and symmetric streaming NDJSON encoding (`encode/2`, `encode!/2`, `encode_to_iodata/2`, `encode_to_iodata!/2` with `:record_separator`).

- `ExJSON.Formatter`: `pretty_print/2`, `pretty_print_to_iodata/2`, `minimize/2`, and `minimize_to_iodata/2` over binaries and iodata.
- `ExJSON.Fragment`: `ExJSON.Fragment.new/1` embeds already-encoded JSON binaries, iodata, or option-aware encoder functions into outer maps and lists without decoding and re-encoding.
- `ExJSON.OrderedObject`: preserves JSON object property order and implements `Access`, `Enumerable`, and `ExJSON.Encoder`.
- `ExJSON.Helpers`: `json_map/1` and `json_map_take/2` macros pre-encode static keys at compile time into `%ExJSON.Fragment{}`.
- `ExJSON.Sigil`: `~j` (compile-time for static literals, runtime for interpolations) and raw `~J` with modifiers `a` (`keys: :atoms`), `A` (`keys: :atoms!`), `r` (`strings: :reference`), and `c` (`strings: :copy`).

```elixir
import ExJSON.Sigil
require ExJSON.Helpers

user = ~j({"id": 1, "name": "Ada"})a
fragment = ExJSON.Helpers.json_map_take(user, [:name, :id])
ExJSON.encode!(%{payload: fragment, raw: ExJSON.Fragment.new(~S({"ok":true}))})
```

See the [Streaming and Untrusted JSON](guides/streaming_and_security.md) guide for chunked NDJSON pipelines, untrusted-input guards, and canonical JSON.

## Migrating from Jason

| Jason | ExJSON | Notes |
| --- | --- | --- |
| `Jason.encode/1,2`, `encode!/1,2` | `ExJSON.encode/1,2`, `encode!/1,2` | Same `:escape`, `:maps`, `:pretty` options plus `sort_keys: true` |
| `Jason.encode_to_iodata/1,2`, `!` | `ExJSON.encode_to_iodata/1,2`, `!` | Validates UTF-8 on the fly without flattening |
| `Jason.decode/1,2`, `decode!/1,2` | `ExJSON.decode/1,2`, `decode!/1,2` | Same `:keys`, `:strings`, `:objects`, `:floats` options plus `:duplicate_keys` and `:max_depth` |
| `@derive {Jason.Encoder, ...}` | `@derive {ExJSON.Encoder, ...}` | Same `:only` and `:except` options; Elixir 1.18+ `JSON.Encoder` structs bridge automatically; other structs and non-JSONable terms raise `Protocol.UndefinedError` |
| `Jason.Formatter` | `ExJSON.Formatter` | Same `pretty_print*` and `minimize*` API |
| `Jason.Fragment` | `ExJSON.Fragment` | Same `new/1` API |
| `Jason.OrderedObject` | `ExJSON.OrderedObject` | Same `Access`, `Enumerable`, and encoding support |
| `Jason.Helpers` | `ExJSON.Helpers` | Same `json_map/1` and `json_map_take/2` macros |
| `Jason.Sigil` | `ExJSON.Sigil` | Same `~j` and `~J` modifiers (`a`, `A`, `r`, `c`) |

One intentional difference to note when migrating:

- `ExJSON` resolves duplicate object keys with last-key-wins by default (`%{"a" => "c"}` for `{"a":"b","a":"c"}`), matching JavaScript `JSON.parse`, Python `json.loads`, Go `encoding/json`, and Rust `serde_json`, whereas `Jason` and Erlang `:json` keep the first key (pass `duplicate_keys: :first` if you need first-key-wins compatibility, or `duplicate_keys: :error` to reject duplicates outright).

See the [Migrating from Jason](guides/migrating_from_jason.md) guide for protocol, exception, benchmark, and `json` 1.x upgrade details.

## Migrating from Elixir Stdlib JSON

| Elixir Stdlib `JSON` | `ExJSON` | Notes |
| --- | --- | --- |
| `JSON.decode/1`, `decode!/1` | `ExJSON.decode/1,2`, `decode!/1,2` | Adds `:keys`, `:strings`, `:objects`, `:floats`, `:duplicate_keys`, and `:max_depth` |
| `JSON.decode/3` | `ExJSON.decode/2` or `ExJSON.Stream.decode/2` | Declarative decode options and lazy chunked / NDJSON streaming |
| `JSON.encode!/1,2` | `ExJSON.encode/1,2`, `encode!/1,2` | Adds non-bang `encode/1,2` plus `:escape`, `:maps`, `:pretty`, and `:sort_keys` |
| `JSON.encode_to_iodata!/1,2` | `ExJSON.encode_to_iodata/1,2`, `!` | Adds non-bang variant and cuts structured encode memory by 33% to 46% (but not for lists of floats) |
| `@derive JSON.Encoder` / `defimpl JSON.Encoder` | Works as-is on Elixir 1.18+, or `@derive ExJSON.Encoder` | Existing `JSON.Encoder` structs bridge automatically; migrate hot structs incrementally |

See the [Migrating from Elixir Stdlib JSON](guides/migrating_from_stdlib_json.md) guide for interop, error-shape, duplicate-key, and benchmark details.

## Benchmarks

Measured with Benchee (`BENCH_INPUTS=all BENCH_WARMUP=1 BENCH_TIME=2 BENCH_MEMORY_TIME=1`) on macOS, Apple M3 Max (16 cores, 48 GB RAM), Elixir 1.20.5, Erlang/OTP 29.2 JIT, comparing `ExJSON` 2.0.2, Elixir stdlib `JSON`, and `Jason` 1.4.5.
`GovTrack` times depend on garbage collection and vary more between runs than the other inputs.
`Canada` contains almost only floats, and all three libraries call the same Erlang function to encode a float, so they encode it with the same memory, and to iodata in almost the same time.

### Decode (`decode!/1`)

| Input | ExJSON avg | Stdlib JSON avg | Jason avg | ExJSON mem | Stdlib JSON mem | Jason mem |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Blockchain | 36.58 μs | 56.69 μs | 78.27 μs | 27.74 KB | 36.37 KB | 51.63 KB |
| Canada | 10.13 ms | 17.80 ms | 26.03 ms | 7.65 MB | 9.79 MB | 11.04 MB |
| Giphy | 639.86 μs | 770.87 μs | 1,010.12 μs | 365.29 KB | 384.94 KB | 690.55 KB |
| GitHub | 117.24 μs | 173.93 μs | 249.39 μs | 64.01 KB | 81.33 KB | 122.80 KB |
| GovTrack | 16.89 ms | 25.22 ms | 31.26 ms | 6.73 MB | 7.68 MB | 11.69 MB |
| Issue 90 | 5.14 ms | 6.03 ms | 16.51 ms | 349.95 KB | 43.02 KB | 1,084.34 KB |
| JSON Generator | 360.62 μs | 571.48 μs | 697.48 μs | 264.27 KB | 330.24 KB | 481.37 KB |
| JSON Generator (Pretty) | 438.79 μs | 650.81 μs | 856.22 μs | 264.27 KB | 330.24 KB | 481.39 KB |
| Pokedex | 181.12 μs | 297.01 μs | 427.65 μs | 223.23 KB | 280.73 KB | 390.03 KB |
| UTF-8 escaped | 79.21 μs | 125.67 μs | 218.83 μs | 52.19 KB | 0.56 KB | 283.81 KB |
| UTF-8 unescaped | 21.88 μs | 44.72 μs | 75.45 μs | 3.34 KB | 0.56 KB | 6.88 KB |

### Encode (`encode!/1`)

| Input | ExJSON avg | Stdlib JSON avg | Jason avg | ExJSON mem | Stdlib JSON mem | Jason mem |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Blockchain | 24.13 μs | 34.06 μs | 61.02 μs | 46.41 KB | 81.04 KB | 78.97 KB |
| Canada | 10.33 ms | 12.52 ms | 12.61 ms | 9.22 MB | 9.22 MB | 9.22 MB |
| Giphy | 274.27 μs | 433.14 μs | 722.35 μs | 459.07 KB | 852.73 KB | 861.60 KB |
| GitHub | 72.77 μs | 100.63 μs | 187.18 μs | 143.17 KB | 219.89 KB | 221.23 KB |
| GovTrack | 13.06 ms | 20.57 ms | 33.46 ms | 11.89 MB | 18.68 MB | 18.90 MB |
| Issue 90 | 3.00 ms | 5.20 ms | 15.12 ms | 560.05 KB | 834.67 KB | 833.05 KB |
| JSON Generator | 264.71 μs | 444.00 μs | 511.01 μs | 417.13 KB | 769.69 KB | 778.26 KB |
| JSON Generator (Pretty) | 266.50 μs | 455.20 μs | 510.40 μs | 417.13 KB | 769.69 KB | 778.26 KB |
| Pokedex | 205.57 μs | 332.15 μs | 532.97 μs | 358.69 KB | 649.82 KB | 659.05 KB |
| UTF-8 escaped | 21.69 μs | 48.89 μs | 74.17 μs | 6.92 KB | 6.87 KB | 6.93 KB |
| UTF-8 unescaped | 19.93 μs | 46.86 μs | 73.08 μs | 5.34 KB | 6.02 KB | 6.09 KB |

### Encode to Iodata (`encode_to_iodata!/1`)

Measured with `BENCH_INPUTS=all BENCH_IODATA=1 BENCH_WARMUP=1 BENCH_TIME=2 BENCH_MEMORY_TIME=1` on the same hardware:

| Input | ExJSON avg | Stdlib JSON avg | Jason avg | ExJSON mem | Stdlib JSON mem | Jason mem |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Blockchain | 14.29 μs | 21.27 μs | 44.47 μs | 46.34 KB | 80.98 KB | 78.91 KB |
| Canada | 7.70 ms | 7.84 ms | 8.02 ms | 9.22 MB | 9.22 MB | 9.22 MB |
| Giphy | 151.72 μs | 288.78 μs | 493.47 μs | 458.98 KB | 852.65 KB | 861.52 KB |
| GitHub | 43.71 μs | 59.34 μs | 135.72 μs | 143.11 KB | 219.83 KB | 221.14 KB |
| GovTrack | 11.52 ms | 17.55 ms | 23.48 ms | 11.89 MB | 18.68 MB | 18.90 MB |
| Issue 90 | 2.59 ms | 4.69 ms | 14.40 ms | 559.97 KB | 834.59 KB | 832.97 KB |
| JSON Generator | 150.08 μs | 284.81 μs | 337.93 μs | 417.05 KB | 769.60 KB | 778.17 KB |
| JSON Generator (Pretty) | 147.13 μs | 283.31 μs | 342.02 μs | 417.05 KB | 769.60 KB | 778.17 KB |
| Pokedex | 116.87 μs | 190.58 μs | 365.75 μs | 358.60 KB | 649.73 KB | 658.96 KB |
| UTF-8 escaped | 19.45 μs | 45.50 μs | 71.27 μs | 6.86 KB | 6.80 KB | 6.87 KB |
| UTF-8 unescaped | 16.87 μs | 44.15 μs | 68.73 μs | 5.28 KB | 5.96 KB | 6.02 KB |

### Options, Structs, and Formatter (`ExJSON` vs `Jason`)

Measured with `mix run bench/options.exs` (interleaved GC-normalized medians, `warmup=2`, `rounds=9`) on the same hardware across `/2` options, built-in structs, `OrderedObject`, `Helpers`, and `ExJSON.Formatter`:

| Workload | ExJSON median | Jason median | Speedup |
| --- | ---: | ---: | ---: |
| `encode!` `pretty: true` (`Pokedex`) | 267 μs | 5,271 μs | 19.74x |
| `Formatter.minimize` (`JSON Generator Pretty`) | 812 μs | 6,689 μs | 8.24x |
| `Formatter.pretty_print` (`Pokedex`) | 553 μs | 3,828 μs | 6.92x |
| `encode!` `maps: :strict` (`Pokedex`) | 255 μs | 981 μs | 3.85x |
| `encode!` `escape: :javascript_safe` (`Giphy`) | 374 μs | 732 μs | 1.96x |
| `decode!` `objects: :ordered_objects` (`Pokedex`) | 195 μs | 362 μs | 1.85x |
| `decode!` `floats: :decimals` (`Pokedex`) | 240 μs | 407 μs | 1.69x |
| `encode!` `OrderedObject` `maps: :strict` (x500) | 585 μs | 984 μs | 1.68x |
| `decode!` `keys: :atoms!` (`Pokedex`) | 294 μs | 427 μs | 1.45x |
| `encode!` `OrderedObject` (x500) | 472 μs | 666 μs | 1.41x |
| `encode!` `escape: :html_safe` (`Giphy`) | 738 μs | 1,003 μs | 1.36x |
| `encode!` maps with `DateTime` + `Decimal` (x500) | 514 μs | 661 μs | 1.29x |
| `encode!` `Helpers.json_map_take` (x500) | 405 μs | 506 μs | 1.25x |
| `encode!` `escape: :unicode_safe` (`UTF-8`) | 171 μs | 196 μs | 1.14x |
| `decode!` `keys: :atoms!` (`Giphy`) | 858 μs | 897 μs | 1.05x |
| `decode!` `strings: :copy` (`Giphy`) | 1,010 μs | 1,031 μs | 1.02x |

### Streaming (`ExJSON.Stream`)

Measured with `mix run bench/streaming.exs` (GC-normalized medians, `warmup=3`, `rounds=9`) on the same hardware:

| Workload | Median | Throughput |
| --- | ---: | ---: |
| `Stream.decode!` `pokedex.json` (55 KB, 4 KiB chunks) | 0.40 ms | 137.2 MB/s |
| `Stream.encode_to_iodata!` NDJSON (5,000 rows, 451 KB) | 1.32 ms | 332.9 MB/s |
| `Stream.encode!` NDJSON (5,000 rows, 451 KB) | 2.40 ms | 183.7 MB/s |
| `Stream.encode!` `sort_keys: true` NDJSON (5,000 rows) | 3.44 ms | 128.0 MB/s |
| `Stream.decode!` 64 KiB chunks (5,000 rows, 451 KB) | 4.59 ms | 96.0 MB/s |
| `Stream.decode!` 64 KiB chunks (`max_buffer_size: 4096`) | 4.47 ms | 98.6 MB/s |
| `Stream.decode_many!` NDJSON (5,000 rows, 451 KB) | 5.60 ms | 78.6 MB/s |

Reproduce these benchmarks locally:

```bash
BENCH_INPUTS=all mix run bench/decode.exs
BENCH_INPUTS=all mix run bench/encode.exs
BENCH_INPUTS=all BENCH_IODATA=1 mix run bench/encode.exs
mix run bench/options.exs
mix run bench/streaming.exs
```

## Logging

Configure verbosity for `:json` independently of other libraries:

```elixir
import Config

config :logger, level: :debug
config :json, log_level: :debug
```

Supported levels are `:error`, `:warn`, `:info` (default), and `:debug`.
Setting Elixir's `:logger` level higher than `:debug` silences `:json` debug logs as well.

## License

`ExJSON` is licensed under the BSD 3-Clause License; see [LICENSE](LICENSE).
The vendored `nst/JSONTestSuite` parsing fixtures under `test/fixtures/json_test_suite/` are MIT-licensed and excluded from the published Hex package.
