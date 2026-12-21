# Changelog

All notable changes to `json` (`ExJSON`) are documented in this file.

## 2.0.0

### Breaking Changes

- Renamed the public module namespace from `JSON.*` to `ExJSON.*` (`ExJSON`, `ExJSON.Encoder`, `ExJSON.Decoder`, `ExJSON.Parser`, `ExJSON.Logger`) to avoid colliding with Elixir 1.18+ standard library `JSON` while keeping OTP application `:json` and Hex package `json`.
- Raised the minimum supported Elixir version to `~> 1.15`.
- Removed legacy Elixir 0.13 `HashDict` and `Record` implementations of `ExJSON.Encoder`.
- Encoded `Date`, `Time`, `NaiveDateTime`, `DateTime`, and optional `Decimal` structs as JSON strings (`ISO 8601` and `Decimal.to_string(value, :normal)`) instead of dumping internal struct fields via the `Any` fallback.

### Added

- Added `ExJSON.encode_to_iodata/1,2` and `ExJSON.encode_to_iodata!/1,2` returning validated JSON iodata without intermediate binary flattening.
- Added `/2` options APIs across `ExJSON.encode/2`, `ExJSON.encode!/2`, `ExJSON.encode_to_iodata/2`, and `ExJSON.encode_to_iodata!/2` supporting `:escape` (`:json`, `:html_safe`, `:javascript_safe`, `:unicode_safe`), `:maps` (`:naive`, `:strict`), and `:pretty` (`false`, `true`, or `ExJSON.Formatter` options).
- Added `/2` options APIs across `ExJSON.decode/2` and `ExJSON.decode!/2` supporting `:keys` (`:strings`, `:atoms`, `:atoms!`, or a 1-arity function), `:strings` (`:reference`, `:copy`), `:objects` (`:maps`, `:ordered_objects`), and `:floats` (`:native`, `:decimals`).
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
- Rebuilt the encoder in `ExJSON.Encoder.Helpers` with forward iodata construction, `0..255` integer literal tables, tail-recursive `:maps.iterator/1` map encoding, and borrow-free SWAR ASCII and UTF-8 string escaping with on-the-fly UTF-8 validation.
- Enforced strict RFC 7159 and ECMA-404 compliance across control characters, UTF-8 sequences, UTF-16 surrogate pairs, numbers, leading zeros, container delimiters, duplicate keys (last-key-wins), and malformed charlists.

## 1.4.1 and Earlier

- Legacy `JSON.*` module namespace releases on Hex.pm (`v0.3.2` through `v1.4.1`).
