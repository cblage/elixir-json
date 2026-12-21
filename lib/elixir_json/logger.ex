defmodule ElixirJSON.Logger do
  @moduledoc """
  Exposes separate log level configuration so developers can set logging
  verbosity for json library

  To configure log level only for json library, add following line in config file

      import Config
      # to make json be very verbose
      config :json, log_level: :debug
      # to make json be silent
      config :json, log_level: :error
  """

  @log_levels [:error, :warn, :info, :debug]

  @spec allowed_levels() :: [Logger.level()]
  def allowed_levels() do
    case Application.get_env(:json, :log_level, :info) do
      :error -> [:error]
      :warn -> [:error, :warn]
      :info -> [:error, :warn, :info]
      :debug -> [:error, :warn, :info, :debug]
      _ -> @log_levels
    end
  end

  @doc false
  @spec enabled?(Logger.level()) :: boolean()
  def enabled?(level) do
    level_enabled?(level, Application.get_env(:json, :log_level, :info))
  end

  defp level_enabled?(:error, _configured), do: true
  defp level_enabled?(:warn, configured), do: configured != :error
  defp level_enabled?(:info, configured), do: configured not in [:error, :warn]
  defp level_enabled?(:debug, configured), do: configured not in [:error, :warn, :info]
  defp level_enabled?(_level, _configured), do: false

  @doc """
  Logs given message to logger at given log level

  Supported log levels are:
  - `:debug` - All messages are logged
  - `:info` - only :info, :warn and :error messages are logged
  - `:warn` - only :warn and :error messages are logged
  - `:error` - only :error messages are logged
  """
  defmacro log(level, message) do
    quote do
      level = unquote(level)

      if ElixirJSON.Logger.enabled?(level) do
        Logger.log(level, unquote(message))
      else
        :ok
      end
    end
  end
end
