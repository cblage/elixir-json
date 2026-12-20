# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
import Config

config :logger,
  level: :info,
  compile_time_purge_matching: [
    [level_lower_than: :info]
  ]

config :json, log_level: :info
