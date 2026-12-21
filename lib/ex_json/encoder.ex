defprotocol ExJSON.Encoder do
  @fallback_to_any true

  @moduledoc """
  Defines the protocol required for converting Elixir types into JSON and inferring their json types.
  """

  @doc """
  Returns a JSON string representation of the Elixir term

  ## Examples
      iex> ExJSON.Encoder.encode({1, :two, "three"})
      {:ok, "[1,\\\"two\\\",\\\"three\\\"]"}

      iex> ExJSON.Encoder.encode([result: "this will be a elixir result"])
      {:ok, "{\\\"result\\\":\\\"this will be a elixir result\\\"}"}

      iex> ExJSON.Encoder.encode(%{a: 1})
      {:ok, "{\\\"a\\\":1}"}
  """
  @spec encode(tuple | list | integer | float | map | atom | term) ::
          {atom, bitstring}
  def encode(term)

  @doc """
  Returns an atom that reprsents the JSON type for the term

  ## Examples
      iex> ExJSON.Encoder.typeof(3)
      :number

      iex> ExJSON.Encoder.typeof({1, :two, "three"})
      :array

      iex> ExJSON.Encoder.typeof([foo: "this will be a elixir result"])
      :object

      iex> ExJSON.Encoder.typeof([result: "this will be a elixir result"])
      :object

      iex> ExJSON.Encoder.typeof(["this will be a elixir result"])
      :array

      iex> ExJSON.Encoder.typeof([foo: "bar"])
      :object
  """
  @spec typeof(term) :: atom
  def typeof(term)
end
