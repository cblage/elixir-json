defmodule ExJSON.TestSupport.ReferenceJSON do
  @moduledoc false

  if Code.ensure_loaded?(JSON) do
    def decode(input), do: JSON.decode(input)
    def decode!(input), do: JSON.decode!(input)
    def encode!(term), do: JSON.encode!(term)
  else
    def decode(input), do: Jason.decode(input)
    def decode!(input), do: Jason.decode!(input)
    def encode!(term), do: Jason.encode!(term)
  end
end
