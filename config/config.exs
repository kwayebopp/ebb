import Config

# OSC target (SuperDirt), tempo and scheduling. All can also be passed to
# Cyclone.Clock.start_link/1.
config :cyclone,
  host: "127.0.0.1",
  port: 57120,
  cps: 0.5,
  latency: 0.2,
  tick: 0.05,
  start_clock: config_env() != :test,
  # :auto boots SuperCollider + SuperDirt (unless something already listens
  # on `port`) and stops them on exit; false leaves SuperDirt to you.
  superdirt: if(config_env() == :test, do: false, else: :auto),
  superdirt_timeout: 60
