defmodule ExJSON.Parser.OptionsHelpers do
  @moduledoc false

  @type key_mode :: :strings | :copy | :atoms | :atoms! | (binary() -> term())
  @type obj_mode ::
          :maps
          | :maps_first
          | :maps_error
          | :ordered_objects
          | :ordered_first
          | :ordered_error
  @type depth_guard :: :infinity | {non_neg_integer(), pos_integer()}
  @type config :: {key_mode(), boolean(), obj_mode(), :native | :decimals, depth_guard()}

  @spec parse_opts!(keyword()) :: :default | config()
  def parse_opts!(opts) when is_list(opts) do
    unless Keyword.keyword?(opts) do
      raise ArgumentError, "expected keyword list of decode options, got: #{inspect(opts)}"
    end

    parse_opts_loop(opts, :strings, :reference, :maps, :native, :last, :infinity)
  end

  def parse_opts!(opts) do
    raise ArgumentError, "expected keyword list of decode options, got: #{inspect(opts)}"
  end

  @spec find_duplicate_key([{term(), term()}]) :: term()
  def find_duplicate_key(rev_pairs) do
    rev_pairs |> :lists.reverse() |> do_find_dup(%{})
  end

  @spec dedup_first([{term(), term()}]) :: [{term(), term()}]
  def dedup_first(rev_pairs) do
    rev_pairs |> :lists.reverse() |> do_dedup_first(%{}, [])
  end

  @spec format_charlist_result({:ok, term()} | {:error, term()}) ::
          {:ok, term()} | {:error, term()}
  def format_charlist_result({:error, {:unexpected_token, bin}}) when is_binary(bin),
    do: {:error, {:unexpected_token, to_charlist(bin)}}

  def format_charlist_result(other), do: other

  @spec charlist_to_binary(list()) :: {:ok, binary()} | :error
  def charlist_to_binary(charlist) do
    case :unicode.characters_to_binary(charlist) do
      bin when is_binary(bin) -> {:ok, bin}
      _ -> :error
    end
  rescue
    ArgumentError -> :error
  end

  defp parse_opts_loop([{:keys, mode} | rest], _k, s, o, f, d, m)
       when mode in [:strings, :copy, :atoms, :atoms!] or is_function(mode, 1),
       do: parse_opts_loop(rest, mode, s, o, f, d, m)

  defp parse_opts_loop([{:keys, other} | _], _k, _s, _o, _f, _d, _m) do
    raise ArgumentError,
          "invalid :keys option: #{inspect(other)} " <>
            "(expected :strings, :copy, :atoms, :atoms!, or a 1-arity function)"
  end

  defp parse_opts_loop([{:strings, mode} | rest], k, _s, o, f, d, m)
       when mode in [:reference, :copy],
       do: parse_opts_loop(rest, k, mode, o, f, d, m)

  defp parse_opts_loop([{:strings, other} | _], _k, _s, _o, _f, _d, _m) do
    raise ArgumentError,
          "invalid :strings option: #{inspect(other)} (expected :reference or :copy)"
  end

  defp parse_opts_loop([{:objects, mode} | rest], k, s, _o, f, d, m)
       when mode in [:maps, :ordered_objects],
       do: parse_opts_loop(rest, k, s, mode, f, d, m)

  defp parse_opts_loop([{:objects, other} | _], _k, _s, _o, _f, _d, _m) do
    raise ArgumentError,
          "invalid :objects option: #{inspect(other)} (expected :maps or :ordered_objects)"
  end

  defp parse_opts_loop([{:floats, :native} | rest], k, s, o, _f, d, m),
    do: parse_opts_loop(rest, k, s, o, :native, d, m)

  defp parse_opts_loop([{:floats, :decimals} | rest], k, s, o, _f, d, m) do
    ensure_decimal_available!()
    parse_opts_loop(rest, k, s, o, :decimals, d, m)
  end

  defp parse_opts_loop([{:floats, other} | _], _k, _s, _o, _f, _d, _m) do
    raise ArgumentError,
          "invalid :floats option: #{inspect(other)} (expected :native or :decimals)"
  end

  defp parse_opts_loop([{:duplicate_keys, mode} | rest], k, s, o, f, _d, m)
       when mode in [:last, :first, :error],
       do: parse_opts_loop(rest, k, s, o, f, mode, m)

  defp parse_opts_loop([{:duplicate_keys, other} | _], _k, _s, _o, _f, _d, _m) do
    raise ArgumentError,
          "invalid :duplicate_keys option: #{inspect(other)} (expected :last, :first, or :error)"
  end

  defp parse_opts_loop([{:max_depth, :infinity} | rest], k, s, o, f, d, _m),
    do: parse_opts_loop(rest, k, s, o, f, d, :infinity)

  defp parse_opts_loop([{:max_depth, limit} | rest], k, s, o, f, d, _m)
       when is_integer(limit) and limit >= 1,
       do: parse_opts_loop(rest, k, s, o, f, d, {limit, limit})

  defp parse_opts_loop([{:max_depth, other} | _], _k, _s, _o, _f, _d, _m) do
    raise ArgumentError,
          "invalid :max_depth option: #{inspect(other)} (expected :infinity or a positive integer)"
  end

  defp parse_opts_loop([{key, _} | _], _k, _s, _o, _f, _d, _m),
    do: raise(ArgumentError, "unknown decode option: #{inspect(key)}")

  defp parse_opts_loop([], :strings, :reference, :maps, :native, :last, :infinity), do: :default

  defp parse_opts_loop([], keys, strings, objects, floats, dup, depth) do
    copy? = strings == :copy
    {normalize_key_mode(keys, copy?), copy?, combine_obj_mode(objects, dup), floats, depth}
  end

  defp combine_obj_mode(:maps, :last), do: :maps
  defp combine_obj_mode(:maps, :first), do: :maps_first
  defp combine_obj_mode(:maps, :error), do: :maps_error
  defp combine_obj_mode(:ordered_objects, :last), do: :ordered_objects
  defp combine_obj_mode(:ordered_objects, :first), do: :ordered_first
  defp combine_obj_mode(:ordered_objects, :error), do: :ordered_error

  if Code.ensure_loaded?(Decimal) do
    defp ensure_decimal_available!, do: :ok
  else
    defp ensure_decimal_available! do
      raise ArgumentError, "decimal library not found, :decimals option not available"
    end
  end

  defp normalize_key_mode(:strings, false), do: :strings
  defp normalize_key_mode(:strings, true), do: :copy
  defp normalize_key_mode(:copy, _copy?), do: :copy
  defp normalize_key_mode(:atoms, _copy?), do: :atoms
  defp normalize_key_mode(:atoms!, _copy?), do: :atoms!
  defp normalize_key_mode(fun, false), do: fun
  defp normalize_key_mode(fun, true), do: fn key -> fun.(:binary.copy(key)) end

  defp do_find_dup([{k, _} | rest], seen) do
    case seen do
      %{^k => _} -> k
      _ -> do_find_dup(rest, Map.put(seen, k, true))
    end
  end

  defp do_dedup_first([{k, _} = pair | rest], seen, acc) do
    case seen do
      %{^k => _} -> do_dedup_first(rest, seen, acc)
      _ -> do_dedup_first(rest, Map.put(seen, k, true), [pair | acc])
    end
  end

  defp do_dedup_first([], _seen, acc), do: :lists.reverse(acc)
end
