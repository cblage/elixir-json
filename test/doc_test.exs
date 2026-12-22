Code.require_file("test_helper.exs", __DIR__)

defmodule DocTest do
  use ExUnit.Case

  doctest ExJSON
  doctest ExJSON.Stream

  doctest ExJSON.Encoder
  doctest ExJSON.Formatter
  doctest ExJSON.Fragment
  doctest ExJSON.OrderedObject
  doctest ExJSON.Helpers
  doctest ExJSON.Sigil

  doctest ExJSON.Parser
  doctest ExJSON.Parser.String
  doctest ExJSON.Parser.Number
  doctest ExJSON.Parser.Array
  doctest ExJSON.Parser.Object
  doctest ExJSON.Parser.Unicode
end
