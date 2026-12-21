defmodule ExJSON.JSONTestSuiteTest do
  use ExUnit.Case, async: true

  alias ExJSON.TestSupport.ReferenceJSON

  @fixture_dir Path.expand("fixtures/json_test_suite", __DIR__)

  @y_files @fixture_dir |> Path.join("y_*.json") |> Path.wildcard() |> Enum.sort()
  @n_files @fixture_dir |> Path.join("n_*.json") |> Path.wildcard() |> Enum.sort()
  @i_files @fixture_dir |> Path.join("i_*.json") |> Path.wildcard() |> Enum.sort()

  test "corpus contains all 318 official nst/JSONTestSuite parsing files" do
    assert length(@y_files) == 95
    assert length(@n_files) == 188
    assert length(@i_files) == 35
  end

  describe "y_* (must accept)" do
    test "accepts all 95 y_* fixtures and matches stdlib JSON across default and options decoders" do
      for path <- @y_files do
        name = Path.basename(path)
        data = File.read!(path)

        case ExJSON.decode(data) do
          {:ok, val} ->
            assert ExJSON.decode!(data) == val, "#{name}: decode!/1 mismatch"
            assert ExJSON.decode!(data, strings: :copy) == val, "#{name}: decode!/2 mismatch"

            if name == "y_object_duplicated_key.json" do
              assert val == %{"a" => "c"}
            else
              assert val == Jason.decode!(data), "#{name}: Jason parity mismatch"
              assert val == ReferenceJSON.decode!(data), "#{name}: reference JSON parity mismatch"
            end

          {:error, reason} ->
            flunk("#{name}: expected {:ok, _}, got {:error, #{inspect(reason)}}")
        end
      end
    end
  end

  describe "n_* (must reject)" do
    test "rejects all 188 n_* fixtures without crashing across default and options decoders" do
      for path <- @n_files do
        name = Path.basename(path)
        data = File.read!(path)

        assert {:error, _} = ExJSON.decode(data), "#{name}: expected error on decode/1"

        assert {:error, _} = ExJSON.decode(data, strings: :copy),
               "#{name}: expected error on decode/2"

        assert_raises_decoder_error(data, name)
      end
    end
  end

  describe "i_* (implementation-defined, must not crash)" do
    test "handles all 35 i_* fixtures consistently without crashing" do
      for path <- @i_files do
        name = Path.basename(path)
        data = File.read!(path)

        case ExJSON.decode(data) do
          {:ok, val} ->
            assert ExJSON.decode!(data) == val, "#{name}: decode!/1 mismatch"
            assert ExJSON.decode!(data, strings: :copy) == val, "#{name}: decode!/2 mismatch"

          {:error, _} ->
            assert {:error, _} = ExJSON.decode(data, strings: :copy),
                   "#{name}: decode/2 disagreed with decode/1"

            assert_raises_decoder_error(data, name)
        end
      end
    end
  end

  defp assert_raises_decoder_error(data, name) do
    ExJSON.decode!(data)
    flunk("#{name}: expected ExJSON.decode!/1 to raise")
  rescue
    ExJSON.Decoder.UnexpectedEndOfBufferError -> :ok
    ExJSON.Decoder.UnexpectedTokenError -> :ok
  end
end
