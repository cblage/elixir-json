defmodule ExJSON.OrderedObject do
  @moduledoc """
  Struct representing a JSON object that preserves property order.

  Implements the `Access` behaviour, `Enumerable` protocol, and `ExJSON.Encoder`.

  ## Examples

      iex> obj = ExJSON.OrderedObject.new([{"b", 2}, {"a", 1}])
      iex> ExJSON.encode!(obj)
      ~S({"b":2,"a":1})

  """

  @behaviour Access

  @type t :: %__MODULE__{values: [{term(), term()}]}

  defstruct values: []

  @doc """
  Creates a new `ExJSON.OrderedObject` from a list of `{key, value}` pairs.
  """
  @spec new([{term(), term()}]) :: t()
  def new(values \\ []) when is_list(values) do
    %__MODULE__{values: values}
  end

  @impl Access
  def fetch(%__MODULE__{values: values}, key), do: do_fetch(values, key)

  @impl Access
  def get_and_update(%__MODULE__{values: values} = obj, key, function)
      when is_function(function, 1) do
    {result, new_values} = do_get_and_update(values, [], key, function)
    {result, %{obj | values: new_values}}
  end

  @impl Access
  def pop(%__MODULE__{values: values} = obj, key, default \\ nil) do
    case do_fetch(values, key) do
      {:ok, value} -> {value, %{obj | values: delete_key(values, key)}}
      :error -> {default, obj}
    end
  end

  defp do_fetch([{key, value} | _rest], key), do: {:ok, value}
  defp do_fetch([_ | rest], key), do: do_fetch(rest, key)
  defp do_fetch([], _key), do: :error

  defp do_get_and_update([{key, current} | rest], acc, key, fun) do
    case fun.(current) do
      {get, value} ->
        {get, :lists.reverse(acc, [{key, value} | rest])}

      :pop ->
        {current, :lists.reverse(acc, rest)}

      other ->
        raise "the given function must return a two-element tuple or :pop, got: #{inspect(other)}"
    end
  end

  defp do_get_and_update([pair | rest], acc, key, fun) do
    do_get_and_update(rest, [pair | acc], key, fun)
  end

  defp do_get_and_update([], acc, key, fun) do
    case fun.(nil) do
      {get, value} ->
        {get, :lists.reverse([{key, value} | acc])}

      :pop ->
        {nil, :lists.reverse(acc)}

      other ->
        raise "the given function must return a two-element tuple or :pop, got: #{inspect(other)}"
    end
  end

  defp delete_key([{key, _} | tail], key), do: delete_key(tail, key)
  defp delete_key([pair | tail], key), do: [pair | delete_key(tail, key)]
  defp delete_key([], _key), do: []
end

defimpl Enumerable, for: ExJSON.OrderedObject do
  def count(%{values: []}), do: {:ok, 0}
  def count(_obj), do: {:error, __MODULE__}

  def member?(%{values: []}, _value), do: {:ok, false}
  def member?(_obj, _value), do: {:error, __MODULE__}

  def slice(%{values: []}), do: {:ok, 0, fn _, _, _ -> [] end}
  def slice(_obj), do: {:error, __MODULE__}

  def reduce(%{values: values}, acc, fun), do: Enumerable.List.reduce(values, acc, fun)
end

defimpl ExJSON.Encoder, for: ExJSON.OrderedObject do
  def encode(%{values: []}), do: {:ok, "{}"}
  def encode(%{values: values}), do: ExJSON.Encoder.Helpers.dict_encode(values)

  def typeof(_obj), do: :object
end

defimpl ExJSON.Encoder.Iodata, for: ExJSON.OrderedObject do
  def encode_iodata(%{values: []}, _opts), do: "{}"

  def encode_iodata(%{values: values}, {:default, cc}),
    do: ExJSON.Encoder.Helpers.encode_pairs_default(values, cc)

  def encode_iodata(%{values: values}, :default),
    do: ExJSON.Encoder.Helpers.encode_pairs_default(values)

  def encode_iodata(%{values: values}, opts),
    do: ExJSON.Encoder.Options.encode_pairs(values, opts)
end
