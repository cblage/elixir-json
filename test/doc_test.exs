Code.require_file("test_helper.exs", __DIR__)

defmodule DocTest do
  use ExUnit.Case

  doctest ElixirJSON

  doctest ElixirJSON.Encoder

  doctest ElixirJSON.Parser
  doctest ElixirJSON.Parser.String
  doctest ElixirJSON.Parser.Number
  doctest ElixirJSON.Parser.Array
  doctest ElixirJSON.Parser.Object
end
