defprotocol ExJSON.Encoder do
  @fallback_to_any true

  @moduledoc """
  Defines the protocol required for converting Elixir types into JSON and inferring their json types.

  ## Deriving

  Structs can derive `ExJSON.Encoder` to omit `:__struct__`, pre-encode static field keys at compile
  time, and propagate encoding options (`:escape`, `:maps`) into field values:

      defmodule User do
        @derive {ExJSON.Encoder, only: [:id, :name]}
        defstruct [:id, :name, :password_hash]
      end

  Supported options:

    * `:only` - encodes only the listed struct fields in the specified order.
    * `:except` - encodes all struct fields except `:__struct__` and the listed fields.

  When no options are given (`@derive ExJSON.Encoder`), all struct fields except `:__struct__` are
  encoded.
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
