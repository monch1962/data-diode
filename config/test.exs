import Config

# In test mode, we use ephemeral ports (0) to avoid conflicts (eaddrinuse)
# when running tests in parallel or if the app is already running.
config :data_diode,
  s1_port: 0,
  s2_port: 0

config :logger, level: :debug

# The health endpoint caches its (process-spawning) sample in production. Tests
# turn the cache off so each request observes the state the test just set up.
config :data_diode, health_cache_ttl_ms: 0
