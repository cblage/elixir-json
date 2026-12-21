defimpl ElixirJSON.Encoder, for: Tuple do
  @doc """
  Encodes an Elixir tuple into a JSON array
  """
  def encode(term), do: ElixirJSON.Encoder.Helpers.encode(term)

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof(_), do: :array
end

defimpl ElixirJSON.Encoder, for: HashDict do
  @doc """
  Encodes an Elixir HashDict into a JSON object
  """
  def encode(dict), do: ElixirJSON.Encoder.Helpers.dict_encode(dict)

  @doc """
  Returns :object
  """
  def typeof(_), do: :object
end

defimpl ElixirJSON.Encoder, for: List do
  @doc """
  Encodes an Elixir List into a JSON array
  """
  def encode([]), do: {:ok, "[]"}

  def encode(list) do
    if Keyword.keyword?(list) do
      ElixirJSON.Encoder.Helpers.dict_encode(list)
    else
      ElixirJSON.Encoder.Helpers.enum_encode(list)
    end
  end

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof([]), do: :array

  def typeof(list) do
    if Keyword.keyword?(list) do
      :object
    else
      :array
    end
  end
end

defimpl ElixirJSON.Encoder, for: Integer do
  @doc """
  Converts Elixir Integers into JSON Numbers
  """
  def encode(number), do: {:ok, Integer.to_string(number)}

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof(_), do: :number
end

defimpl ElixirJSON.Encoder, for: Float do
  @doc """
  Converts Elixir Floats into JSON Numbers
  """
  def encode(number), do: {:ok, :erlang.float_to_binary(number, [:short])}

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof(_), do: :number
end

defimpl ElixirJSON.Encoder, for: Atom do
  @doc """
  Converts Elixir Atoms into their JSON equivalents
  """
  def encode(nil), do: {:ok, "null"}
  def encode(false), do: {:ok, "false"}
  def encode(true), do: {:ok, "true"}

  def encode(atom) when is_atom(atom),
    do: atom |> Atom.to_string() |> ElixirJSON.Encoder.Helpers.encode_string()

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof(boolean) when is_boolean(boolean), do: :boolean
  def typeof(nil), do: :null
  def typeof(atom) when is_atom(atom), do: :string
end

defimpl ElixirJSON.Encoder, for: BitString do
  @doc """
  Converts Elixir String into JSON String
  """
  def encode(bitstring) when is_binary(bitstring),
    do: ElixirJSON.Encoder.Helpers.encode_string(bitstring)

  def encode(_bitstring), do: {:error, :invalid_bitstring}

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof(_), do: :string
end

defimpl ElixirJSON.Encoder, for: Record do
  @doc """
  Encodes elixir records into json objects
  """
  def encode(record), do: record.to_keywords |> ElixirJSON.Encoder.Helpers.dict_encode()

  @doc """
  Encodes a record into a JSON object
  """
  def typeof(_), do: :object
end

defimpl ElixirJSON.Encoder, for: Map do
  @doc """
  Encodes maps into object
  """
  def encode(map), do: map |> ElixirJSON.Encoder.Helpers.dict_encode()

  @doc """
  Returns an atom that represents the JSON type for the term
  """
  def typeof(_), do: :object
end

defimpl ElixirJSON.Encoder, for: Any do
  @moduledoc """
  Falllback module for encoding any other values
  """

  @doc """
  Encodes a map into a JSON object
  """
  def encode(%{} = struct) do
    struct
    |> Map.to_list()
    |> ElixirJSON.Encoder.Helpers.dict_encode()
  end

  def encode(x) do
    x
    |> Kernel.inspect()
    |> ElixirJSON.Encoder.Helpers.encode_string()
  end

  @doc """
  Fallback method
  """
  def typeof(struct) when is_map(struct), do: :object
  def typeof(_), do: :string
end
