defmodule ExJSON.DecoderLoggerAndApiTest do
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  require Logger
  require ExJSON.Logger

  alias ExJSON.Decoder
  alias ExJSON.DecoderTestSupport.CustomOk
  alias ExJSON.DecoderTestSupport.CustomUnknownError

  setup do
    orig_json_level = Application.fetch_env(:json, :log_level)
    orig_logger_level = Logger.level()

    on_exit(fn ->
      Logger.configure(level: orig_logger_level)

      case orig_json_level do
        {:ok, level} -> Application.put_env(:json, :log_level, level)
        :error -> Application.delete_env(:json, :log_level)
      end
    end)

    :ok
  end

  describe "ExJSON.Logger level filtering" do
    test "reports allowed levels and enabled?/1 for every configured level" do
      cases = [
        {:error, [:error], [error: true, warn: false, info: false, debug: false]},
        {:warn, [:error, :warn], [error: true, warn: true, info: false, debug: false]},
        {:info, [:error, :warn, :info], [error: true, warn: true, info: true, debug: false]},
        {:debug, [:error, :warn, :info, :debug],
         [error: true, warn: true, info: true, debug: true]},
        {:verbose, [:error, :warn, :info, :debug],
         [error: true, warn: true, info: true, debug: true]}
      ]

      for {configured, expected_levels, checks} <- cases do
        Application.put_env(:json, :log_level, configured)
        assert ExJSON.Logger.allowed_levels() == expected_levels

        for {level, expected_enabled} <- checks do
          assert ExJSON.Logger.enabled?(level) == expected_enabled
        end

        assert ExJSON.Logger.enabled?(:unknown_level) == false
      end

      Application.delete_env(:json, :log_level)
      assert ExJSON.Logger.allowed_levels() == [:error, :warn, :info]
      assert ExJSON.Logger.enabled?(:info) == true
      assert ExJSON.Logger.enabled?(:debug) == false
    end

    test "skips evaluating log message closures when level is disabled" do
      Application.put_env(:json, :log_level, :error)

      assert :ok =
               ExJSON.Logger.log(:debug, fn ->
                 flunk("disabled debug log closure must not run")
               end)
    end
  end

  describe "ExJSON.decode!/1 and ExJSON.Decoder debug logging and protocol dispatch" do
    test "exercises debug log paths across binary, charlist, bitstring, and custom decoder inputs" do
      Application.put_env(:json, :log_level, :debug)
      Logger.configure(level: :debug)

      log_output =
        capture_log([level: :debug], fn ->
          assert ExJSON.decode!("{\"ok\":1}") == %{"ok" => 1}
          assert ExJSON.decode!(~c"[1,2]") == [1, 2]
          assert ExJSON.decode!(%CustomOk{value: :ok_val}) == :ok_val

          assert {:ok, %{"a" => 1}} = Decoder.decode("{\"a\":1}")
          assert {:error, {:unexpected_token, "bad"}} = Decoder.decode("bad")
          assert {:ok, [1, 2]} = Decoder.decode(~c"[1,2]")
          assert {:error, {:unexpected_token, ~c"bad"}} = Decoder.decode(~c"bad")
          assert {:error, :unexpected_end_of_buffer} = Decoder.decode(~c"[1,")
          assert {:error, {:unexpected_token, [0xD800]}} = Decoder.decode([0xD800])
          assert {:error, {:unexpected_token, [?a | ?b]}} = Decoder.decode([?a | ?b])

          assert_raise ExJSON.Decoder.UnexpectedTokenError, fn ->
            ExJSON.decode!(~c"bad")
          end

          assert_raise ExJSON.Decoder.UnexpectedEndOfBufferError, fn ->
            ExJSON.decode!(~c"[1,")
          end

          assert_raise ExJSON.Decoder.UnexpectedTokenError, fn ->
            ExJSON.decode!([0xD800])
          end

          assert_raise ExJSON.Decoder.UnexpectedTokenError, fn ->
            ExJSON.decode!(<<1::1>>)
          end

          assert_raise ExJSON.Decoder.Error, "Invalid JSON - unknown error", fn ->
            ExJSON.decode!(%CustomUnknownError{reason: :custom_failure})
          end
        end)

      assert String.contains?(log_output, "ExJSON.decode!")
      assert String.contains?(log_output, "ExJSON.Decoder.BitString.decode")
      assert String.contains?(log_output, "ExJSON.Decoder.List.decode")
    end
  end
end
