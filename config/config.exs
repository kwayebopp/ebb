import Config

# OSC target (SuperDirt), tempo and scheduling. All can also be passed to
# Cyclone.Clock.start_link/1.
config :cyclone,
  host: "127.0.0.1",
  port: 57120,
  cps: 0.5,
  latency: 0.2,
  tick: 0.05,
  start_clock: config_env() != :test
