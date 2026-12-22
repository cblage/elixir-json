defmodule ExJSON.Helpers do
  @moduledoc """
  Compile-time macros for partial JSON object encoding.

  Macros in this module pre-encode static object keys at compile time and return
  an `%ExJSON.Fragment{}` that can be passed directly to `ExJSON.encode/1,2`,
  `ExJSON.encode!/1,2`, `ExJSON.encode_to_iodata/1,2`, and
  `ExJSON.encode_to_iodata!/1,2`.
  """

  alias ExJSON.Encoder.Helpers, as: EncoderHelpers
  alias ExJSON.Encoder.Options, as: EncoderOptions
  alias ExJSON.Fragment

  @doc """
  Encodes a JSON object from a compile-time keyword list into an `%ExJSON.Fragment{}`.

  Preserves the exact key order and evaluates value expressions once at the call site.

  ## Examples

      iex> require ExJSON.Helpers
      iex> fragment = ExJSON.Helpers.json_map(foo: 1, bar: 2)
      iex> ExJSON.encode!(fragment)
      ~S({"foo":1,"bar":2})

  """
  defmacro json_map(kv) do
    kv_values = Macro.expand(kv, __CALLER__)
    validate_keyword_entries!(kv_values, :json_map)

    case kv_values do
      [] ->
        quote do
          %Fragment{encode: fn _opts -> "{}" end}
        end

      entries ->
        kv_vars = Enum.map(entries, fn {key, _expr} -> {key, generated_var(key)} end)
        vars = Enum.map(kv_vars, &elem(&1, 1))
        exprs = Enum.map(entries, &elem(&1, 1))
        fragment_ast = build_fragment_ast(kv_vars)

        quote do
          {unquote_splicing(vars)} = {unquote_splicing(exprs)}
          unquote(fragment_ast)
        end
    end
  end

  @doc """
  Encodes a JSON object from a map variable and a compile-time list of atom keys
  into an `%ExJSON.Fragment{}`.

  Equivalent to calling `Map.take/2` with compile-time pre-encoded keys in the
  order listed in `take`. Raises `ArgumentError` if `map` is not a map or is
  missing any listed key.

  ## Examples

      iex> require ExJSON.Helpers
      iex> map = %{a: 1, b: 2, c: 3}
      iex> fragment = ExJSON.Helpers.json_map_take(map, [:c, :b])
      iex> ExJSON.encode!(fragment)
      ~S({"c":3,"b":2})

  """
  defmacro json_map_take(map, take) do
    keys = Macro.expand(take, __CALLER__)
    validate_take_keys!(keys)

    case keys do
      [] ->
        quote generated: true do
          case unquote(map) do
            %{} ->
              %Fragment{encode: fn _opts -> "{}" end}

            other ->
              raise ArgumentError, "expected a map, got: #{inspect(other)}"
          end
        end

      _ ->
        kv_vars = Enum.map(keys, &{&1, generated_var(&1)})
        fragment_ast = build_fragment_ast(kv_vars)

        quote generated: true do
          case unquote(map) do
            %{unquote_splicing(kv_vars)} ->
              unquote(fragment_ast)

            other ->
              raise ArgumentError,
                    "expected a map with keys: #{unquote(inspect(keys))}, got: #{inspect(other)}"
          end
        end
    end
  end

  defp validate_keyword_entries!(entries, macro_name) do
    unless Keyword.keyword?(entries) do
      raise ArgumentError,
            "expected a compile-time keyword list in #{macro_name}/1, got: #{inspect(entries)}"
    end

    keys = Keyword.keys(entries)

    if length(keys) != length(Enum.uniq(keys)) do
      raise ArgumentError, "duplicate keys in #{macro_name}/1: #{inspect(keys)}"
    end
  end

  defp validate_take_keys!(keys) do
    unless is_list(keys) and Enum.all?(keys, &is_atom/1) do
      raise ArgumentError,
            "expected a compile-time list of atom keys in json_map_take/2, got: #{inspect(keys)}"
    end

    if length(keys) != length(Enum.uniq(keys)) do
      raise ArgumentError, "duplicate keys in json_map_take/2: #{inspect(keys)}"
    end
  end

  defp build_fragment_ast(kv_vars) do
    cc_var = Macro.unique_var(:cc, __MODULE__)
    opts_var = Macro.unique_var(:opts, __MODULE__)
    default_iodata = build_default_iodata(kv_vars, cc_var)
    opts_iodata = build_opts_iodata(kv_vars, opts_var)

    quote do
      %Fragment{
        encode: fn
          {:default, unquote(cc_var)} ->
            unquote(default_iodata)

          :default ->
            unquote(cc_var) = EncoderHelpers.check_pattern()
            unquote(default_iodata)

          unquote(opts_var) ->
            unquote(opts_iodata)
        end
      }
    end
  end

  defp build_default_iodata(kv_vars, cc_var) do
    kv_vars
    |> Enum.with_index()
    |> Enum.flat_map(fn {{key, var}, idx} ->
      sep = if idx == 0, do: "{", else: ","
      {:ok, encoded_key} = EncoderHelpers.encode_string(Atom.to_string(key))
      prefix = sep <> encoded_key <> ":"
      [prefix, quote(do: EncoderHelpers.encode_iodata(unquote(var), unquote(cc_var)))]
    end)
    |> close_improper_brace()
  end

  defp build_opts_iodata(kv_vars, opts_var) do
    kv_vars
    |> Enum.with_index()
    |> Enum.flat_map(fn {{key, var}, idx} ->
      sep = if idx == 0, do: "{", else: ","
      key_str = Atom.to_string(key)

      key_parts =
        if all_escape_safe_ascii?(key_str) do
          ["#{sep}\"#{key_str}\":"]
        else
          [sep, quote(do: EncoderOptions.encode_key(unquote(key_str), unquote(opts_var))), ?:]
        end

      key_parts ++ [quote(do: EncoderOptions.encode_value(unquote(var), unquote(opts_var)))]
    end)
    |> close_improper_brace()
  end

  defp close_improper_brace([last]), do: [{:|, [], [last, "}"]}]
  defp close_improper_brace([head | tail]), do: [head | close_improper_brace(tail)]

  defp all_escape_safe_ascii?(<<c, rest::binary>>)
       when c >= 0x20 and c < 0x7F and c != ?" and c != ?\\ and c != ?/ and c != ?<,
       do: all_escape_safe_ascii?(rest)

  defp all_escape_safe_ascii?(<<>>), do: true
  defp all_escape_safe_ascii?(_), do: false

  defp generated_var(:_), do: {:__, [generated: true], __MODULE__.FieldUnderscore}
  defp generated_var(name), do: {name, [generated: true], __MODULE__.Field}
end
