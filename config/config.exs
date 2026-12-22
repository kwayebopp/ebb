import Config

# OSC target (SuperDirt), tempo and scheduling. All can also be passed to
# Ebb.Clock.start_link/1.
config :ebb,
  host: "127.0.0.1",
  port: 57120,
  cps: 0.5,
  latency: 0.2,
  tick: 0.05,
  start_clock: config_env() != :test,
  # :auto boots SuperCollider + SuperDirt (unless something already listens
  # on `port`) and stops them on exit; false leaves SuperDirt to you.
  superdirt: if(config_env() == :test, do: false, else: :auto),
  superdirt_timeout: 60,
  # Tidal-style OSC control (see Ebb.Listener); 6010 is Tidal's port
  ctrl_listen: config_env() != :test,
  ctrl_host: "127.0.0.1",
  ctrl_port: 6010,
  # Pattern server for other languages (see Ebb.Server). A host other than
  # loopback needs server_token set.
  server_listen: config_env() != :test,
  server_host: "127.0.0.1",
  server_port: 6013,
  server_token: nil
