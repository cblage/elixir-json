# Changelog

All notable changes to `json` (`ExJSON`) are documented in this file.

## 2.0.2

### Performance

- Sped up `decode!/1` by 3.7x over 2.0.1, with 72% less memory, on `Canada`, a new benchmark input with 111,080 decimals.
  2.0.1 needed twice as long as stdlib `JSON` for this input, and 2.0.2 is 1.88x faster than stdlib `JSON`.
- Negative numbers, decimals with 17 or more digits, numbers with an exponent, and integers with 19 to 35 digits now decode 2x to 10x faster than in 2.0.1, also with `decode/2` options (`floats: :decimals` is unchanged).
  The decoder reads them in the same loop as all other values, and converts most of these decimals without `:erlang.binary_to_float/1`.
- Decimals with one or two digits after the point take about 5% longer in arrays than in 2.0.1.
- Strings with quotes, backslashes, line breaks, other control characters, accents, or emoji are now faster to decode and to encode.
  Up to about 100 bytes, most kinds decode 1.4x to 4.8x faster than in 2.0.1, and encode 1.2x to 7.6x faster.
  2.0.1 needed more than twice as long as stdlib `JSON` or `Jason` for some of these strings, and 2.0.2 is faster than both or about equal.
- Longer strings that contain JSON decode about 2.7x faster and encode 3.5x to 4.2x faster, and longer strings that contain HTML decode 1.8x to 2.3x faster and encode 2.3x to 2.9x faster.
- Some kinds of strings take up to 22% longer than in 2.0.1.
  When encoding, these are lists of short Japanese text with ASCII letters, a short line before a long text, and some texts with a line break every 30 to 60 bytes.
  When decoding, these are hundreds of `\uXXXX` escapes in a row and long Greek text with many accents.
  Stdlib `JSON` is still up to 15% faster for `encode_to_iodata!/1` of long texts with a line break every 30 to 40 bytes.
- Inputs with many of these strings need up to 35% more heap memory, for example `Issue 90` 11% more to decode and 22% more to encode.
  The memory columns of the benchmark tables go up more than this, because Benchee does not count the memory that the C functions of the runtime allocate, and 2.0.1 used these functions for such strings.
- An error in a very long string takes longer to report, because the decoder reads the string again to find the exact position.
  At the end of a string of 2 MB, it takes up to 5 ms for normal text and 34 ms for text with only `\uXXXX` pairs.

### Documentation

- Added the `Canada` input to `bench/decode.exs` and `bench/encode.exs`, and updated the benchmark tables.

## 2.0.1

### Performance

- Sped up `encode_to_iodata!/1` by 1.10x to 1.67x, `encode!/1` by 1.08x to 1.36x, and `decode!/1` by up to 1.21x over 2.0.0 on the 10 benchmark inputs by scanning strings of 8 to 27 bytes with 7-byte SWAR instead of `:binary.match/2` and by shortening the SWAR check for quotes, backslashes, and control bytes in the encoder and decoder.
- Sped up `encode!/2` with `pretty: true` by 1.44x to 3.30x over 2.0.0 on the same inputs, with 60% to 67% less memory on the structured ones, by writing line breaks and indentation during encoding instead of in a second pass over the compact JSON.
  JSON that is already encoded (`ExJSON.Fragment`, `ExJSON.Helpers`, and the output of custom encoders) still needs that second pass.
- Without `pretty:`, encoding now allocates 11% to 29% more memory than 2.0.0 on most structured inputs, which is still 33% to 46% less than stdlib `JSON`.
  A single encode of a document larger than about 1 MB can take longer than in 2.0.0 because of the extra garbage collection.

### Documentation

- Updated the benchmark tables and replaced references to RFC 7159 with its successor RFC 8259.
- Added `bench/streaming.exs`, which prints the streaming table.
  The 2.0.0 table came from code in `mix run -e`, which is up to three times slower than a compiled script, so its numbers cannot be compared with the new ones.

## 2.0.0

### Breaking Changes

- Renamed the public module namespace from `JSON.*` to `ExJSON.*` (`ExJSON`, `ExJSON.Encoder`, `ExJSON.Decoder`, `ExJSON.Parser`, `ExJSON.Logger`) to avoid colliding with Elixir 1.18+ standard library `JSON` while keeping OTP application `:json` and Hex package `json`.
- Raised the minimum supported Elixir version to `~> 1.15`.
- Removed legacy Elixir 0.13 `HashDict` and `Record` implementations of `ExJSON.Encoder`.
- Encoded `Date`, `Time`, `NaiveDateTime`, `DateTime`, Elixir 1.17+ `Duration`, and optional `Decimal` structs as JSON strings (`ISO 8601` and `Decimal.to_string(value, :normal)`) instead of dumping internal struct fields via the `Any` fallback.
- Raised `Protocol.UndefinedError` on structs without an explicit or derived `ExJSON.Encoder` implementation and on non-JSONable fallback terms such as PIDs, ports, references, and functions (matching `Jason` and stdlib `JSON` and preventing accidental serialization of internal struct fields such as Ecto `__meta__`).
- Quoted non-string map keys (`%{1 => "a"}`, `%{nil => 1}`, `%{true => 1}`) as valid RFC 7159 JSON strings via `Atom.to_string/1`, `Integer.to_string/1`, or `String.Chars.to_string/1` instead of emitting unquoted tokens.

### Added

- Added `ExJSON.encode_to_iodata/1,2` and `ExJSON.encode_to_iodata!/1,2` returning validated JSON iodata without intermediate binary flattening.
- Added `/2` options APIs across `ExJSON.encode/2`, `ExJSON.encode!/2`, `ExJSON.encode_to_iodata/2`, and `ExJSON.encode_to_iodata!/2` supporting `:escape` (`:json`, `:html_safe`, `:javascript_safe`, `:unicode_safe`), `:maps` (`:naive`, `:strict`), `:pretty` (`false`, `true`, or `ExJSON.Formatter` options), and `:sort_keys` (`false`, `true`).
- Added `/2` options APIs across `ExJSON.decode/2` and `ExJSON.decode!/2` supporting `:keys` (`:strings`, `:copy`, `:atoms`, `:atoms!`, or a 1-arity function), `:strings` (`:reference`, `:copy`), `:objects` (`:maps`, `:ordered_objects`), `:floats` (`:native`, `:decimals`), `:duplicate_keys` (`:last`, `:first`, `:error`), and `:max_depth` (`:infinity` or a positive integer).
- Added `ExJSON.Stream` (`decode/2`, `decode!/2`, `decode_many/2`, `decode_many!/2`, `encode/2`, `encode!/2`, `encode_to_iodata/2`, `encode_to_iodata!/2`) for lazy chunked streaming and NDJSON / concatenated JSON with 7-byte SWAR framing and incremental `:max_depth` and `:max_buffer_size` guards.
- Added automatic Elixir 1.18+ `JSON.Encoder` interoperability for third-party structs that explicitly implement or derive stdlib `JSON.Encoder` while keeping strict `Protocol.UndefinedError` on structs implementing neither protocol.
- Added `@derive ExJSON.Encoder` (with `:only` and `:except` options and `Protocol.derive/3` support) to omit `:__struct__`, pre-encode static field keys at compile time, and propagate encoding options into struct values.
- Added `ExJSON.Formatter` (`pretty_print/2`, `pretty_print_to_iodata/2`, `minimize/2`, `minimize_to_iodata/2`) for binaries and iodata.
- Added `ExJSON.Fragment` (`new/1`) to inject pre-encoded JSON binaries, iodata, or option-aware encoder functions without decoding and re-encoding.
- Added `ExJSON.OrderedObject` (`new/0,1`, `Access`, `Enumerable`, `ExJSON.Encoder`) to preserve JSON object key order.
- Added `ExJSON.Helpers` (`json_map/1`, `json_map_take/2`) for compile-time partial JSON object encoding.
- Added `ExJSON.Sigil` (`~j` and `~J`) with `a`, `A`, `r`, and `c` modifiers.
- Added optional `:decimal` (`~> 1.0 or ~> 2.0 or ~> 3.0`) dependency support for encoding and decoding `Decimal` structs.
- Added exact byte `position` reporting and 64-byte UTF-8-safe token preview truncation to `ExJSON.Decoder.UnexpectedTokenError` and `ExJSON.Decoder.UnexpectedEndOfBufferError`.
- Added the full 318-file `nst/JSONTestSuite` parsing corpus, deterministic randomized parity tests against stdlib `JSON`, and Dialyzer analysis in CI.

### Performance and Compliance

- Rebuilt the decoder in `ExJSON.Parser` and `ExJSON.Parser.String` using a tagless manual continuation stack, borrow-free 56-bit SWAR string scanning, packed-fixnum escape batching, lazy per-string UTF-8 validation, and Clinger exact binary64 decimal parsing.
- Rebuilt the encoder across `ExJSON.Encoder.Helpers` and `encode*/2` with forward iodata construction, `0..255` integer literal tables, coalesced map separators, direct built-in struct fast paths, injective homogeneous-key `maps: :strict` checks, and borrow-free SWAR string escaping with on-the-fly UTF-8 validation.
- Rebuilt `decode/2` and `decode!/2` options parsing with two-mask 7-byte SWAR string scanning, match-context reuse, packed-fixnum simple-escape batching, and direct `%Decimal{}` construction, and rebuilt `ExJSON.Formatter` with zero-closure forward iodata and precomputed indent literals.
- Enforced strict RFC 7159 and ECMA-404 compliance across control characters, UTF-8 sequences, UTF-16 surrogate pairs, numbers, leading zeros, container delimiters, duplicate keys (last-key-wins), and malformed charlists.

## 1.4.1 and Earlier

- Legacy `JSON.*` module namespace releases on Hex.pm (`v0.3.2` through `v1.4.1`).
