# Streaming and Untrusted JSON

`ExJSON` provides bounded decoding guards for untrusted payloads, lazy NDJSON and chunked streaming in `ExJSON.Stream`, and deterministic key ordering for signed or cached JSON.

## Decoding Untrusted JSON

When decoding JSON from external HTTP bodies, webhooks, or message queues, combine the built-in decode guards rather than trusting input shape:

```elixir
ExJSON.decode(body,
  max_depth: 64,
  duplicate_keys: :error,
  strings: :copy
)
```

- **`:max_depth`** (`:infinity` by default) caps `{}` and `[]` nesting depth in `O(1)` time without allocating extra stack frames.
  Inputs deeper than the limit fail immediately with `{:error, {:max_depth_exceeded, limit}}` (or `ExJSON.Decoder.Error` with `reason: {:max_depth_exceeded, limit}`).
- **`:duplicate_keys`** (`:last` by default) accepts `:last`, `:first`, or `:error`.
  Passing `duplicate_keys: :error` rejects objects containing repeated keys with `{:error, {:duplicate_key, key}}`, avoiding parser-differential bugs when an upstream proxy or signature verifier uses first-key-wins while your application uses last-key-wins.
- **`:keys`** (`:strings` by default) should remain `:strings` or `:copy` for untrusted input.
  Never pass `keys: :atoms` on untrusted payloads because BEAM atoms are not garbage-collected.
  Use `keys: :atoms!` only when every valid key already exists as an atom in your application.
- **`:strings`** (`:reference` by default) creates sub-binary slices pointing into the input binary for speed.
  When decoded values outlive the request in ETS tables, GenServer state, or caches, pass `strings: :copy` (or `keys: :copy` to copy object keys only) so the source binary can be reclaimed.

## Safe HTML and JavaScript Embedding

The default `:json` escape mode escapes `"`, `\`, and ASCII control characters `0x00..0x1F` per RFC 7159.
When injecting encoded JSON into an HTML `<script>` tag, pass `escape: :html_safe` so `/`, `<`, `U+2028`, and `U+2029` are escaped as well:

```elixir
ExJSON.encode!(payload, escape: :html_safe)
```

Use `escape: :javascript_safe` when embedding output as a JavaScript JSON value expression (escaping `U+2028` and `U+2029`), or `escape: :unicode_safe` to emit pure ASCII with `\uXXXX` and UTF-16 surrogate escapes.
Embedding JSON inside a surrounding single-quoted or template-literal JavaScript string requires separate context-specific escaping because `:javascript_safe` does not escape apostrophes or backticks.

## Lazy Streaming and NDJSON Decoding

`ExJSON.Stream.decode/2` and `ExJSON.Stream.decode!/2` frame values incrementally across arbitrary binary or iodata chunk boundaries using a 7-byte SWAR scanner.
Chunks may split mid-UTF-8 sequence, mid-escape, mid-number, or mid-container, and records may be separated by newlines (NDJSON), arbitrary whitespace, or nothing at all (`{"a":1}{"b":2}`).

```elixir
File.stream!("events.ndjson", [], 65_536)
|> ExJSON.Stream.decode!(max_depth: 32, max_buffer_size: 1_048_576)
|> Stream.each(&process_event/1)
|> Stream.run()
```

### Bounding Memory with `:max_buffer_size`

`:max_depth` stops deeply nested payloads such as `[[[[...`, while `:max_buffer_size` caps the byte length of any single JSON value in the stream.
Because `:max_buffer_size` is enforced per value rather than per chunk, a 64 KiB chunk holding hundreds of 200-byte NDJSON records succeeds under `max_buffer_size: 4096`, while an unbounded unclosed string or oversized flat array fails immediately with `{:error, {:max_buffer_size_exceeded, limit}}`.

### Lazy Error Handling and Multi-Document Binaries

Non-bang `ExJSON.Stream.decode/2` emits `{:ok, value}` for every valid record ahead of a malformed or oversized record, emits `{:error, reason}` once, and halts the stream.
For an already-buffered NDJSON or concatenated-JSON binary, call `ExJSON.Stream.decode_many/2` or `ExJSON.Stream.decode_many!/2` directly:

```elixir
{:ok, [%{"id" => 1}, %{"id" => 2}]} =
  ExJSON.Stream.decode_many(~S({"id":1}) <> "\n" <> ~S({"id":2}) <> "\n", max_buffer_size: 1024)
```

## Lazy NDJSON Encoding

`ExJSON.Stream.encode/2`, `ExJSON.Stream.encode!/2`, `ExJSON.Stream.encode_to_iodata/2`, and `ExJSON.Stream.encode_to_iodata!/2` parse encoding options once per stream and lazily serialize any `Enumerable` with `:record_separator` (default `"\n"`):

```elixir
Repo.transaction(fn ->
  MyApp.Event
  |> Repo.stream()
  |> ExJSON.Stream.encode_to_iodata!(sort_keys: true)
  |> Stream.into(File.stream!("export.ndjson"))
  |> Stream.run()
end)
```

Use `encode_to_iodata/2` or `encode_to_iodata!/2` when writing to files, sockets, or Plug chunked responses to skip per-record binary flattening.

## Deterministic Canonical JSON

Erlang/OTP does not guarantee map key iteration order across BEAM runs or map sizes.
Pass `sort_keys: true` when encoding payloads for HMAC signatures, content hashing, cache keys, or snapshot tests:

```elixir
canonical = ExJSON.encode!(payload, sort_keys: true, maps: :strict)
signature = :crypto.mac(:hmac, :sha256, secret, canonical)
```

Plain maps and keyword lists sort their encoded keys in ascending UTF-8 byte order across every `:escape` mode, and `maps: :strict` rejects collisions in the same pass.
Explicitly ordered structures (`ExJSON.OrderedObject`, `@derive ExJSON.Encoder`, and `ExJSON.Helpers`) retain their declared field order.
