defmodule ExJSON.Sigil do
  @moduledoc """
  Provides the `~j` and `~J` sigils for decoding JSON literals and strings.

  Static literals without interpolation are decoded at compile time.

  ## Modifiers

    * `a` - decodes object keys as atoms (`keys: :atoms`).
    * `A` - decodes object keys as existing atoms (`keys: :atoms!`).
    * `r` - keeps sub-binary string references (`strings: :reference`).
    * `c` - copies decoded strings (`strings: :copy`).

  ## Examples

      iex> import ExJSON.Sigil
      iex> ~j({"a": 1})a
      %{a: 1}

      iex> import ExJSON.Sigil
      iex> ~J({"raw": "\\u0041"})
      %{"raw" => "A"}

  """

  @doc """
  Handles the `~j` sigil for JSON strings with optional interpolation.

  Decodes static literals at compile time and interpolated strings at runtime.
  """
  defmacro sigil_j(term, modifiers)

  defmacro sigil_j({:<<>>, _meta, [string]}, modifiers) when is_binary(string) do
    Macro.escape(ExJSON.decode!(string, mods_to_opts!(modifiers)))
  end

  defmacro sigil_j(term, modifiers) do
    opts = mods_to_opts!(modifiers)
    quote(do: ExJSON.decode!(unquote(term), unquote(opts)))
  end

  @doc """
  Handles the `~J` sigil for raw JSON strings without Elixir interpolation or
  escape processing, decoding at compile time.
  """
  defmacro sigil_J(term, modifiers)

  defmacro sigil_J({:<<>>, _meta, [string]}, modifiers) when is_binary(string) do
    Macro.escape(ExJSON.decode!(string, mods_to_opts!(modifiers)))
  end

  defp mods_to_opts!(modifiers) do
    Enum.map(modifiers, fn
      ?a -> {:keys, :atoms}
      ?A -> {:keys, :atoms!}
      ?r -> {:strings, :reference}
      ?c -> {:strings, :copy}
      m -> raise ArgumentError, "unknown sigil modifier #{<<?", m, ?">>}"
    end)
  end
end
