defmodule DataDiode.Application do
  @moduledoc """
  Main application module for the Data Diode.
  Initializes and supervises all child processes.

  Harsh environment configuration:
  - Increased max_restarts (50 instead of 20) for unstable conditions
  - Extended max_seconds window (10 instead of 5)
  - All critical processes monitored by supervisor
  - Environmental monitoring and health checking
  - Power management for UPS integration
  """
  use Application
  require Logger

  # Compile-time environment (Mix is unavailable inside a release).
  @env Mix.env()

  @impl true
  @spec start(Application.start_type(), [term()]) :: {:ok, pid()}
  def start(_type, _args) do
    # Setup log rotation before starting logger
    setup_log_rotation()

    # Validate configuration before starting any processes
    DataDiode.ConfigValidator.validate!()

    # Define the children processes the supervisor must start and monitor.
    children = [
      # 0. Circuit Breaker Registry (must be first)
      {Registry, keys: :unique, name: DataDiode.CircuitBreakerRegistry},

      # 1. Operational Metrics Agent
      %{
        id: DataDiode.Metrics,
        start: {DataDiode.Metrics, :start_link, [[]]},
        type: :worker
      },

      # 1.5. Per-IP Rate Limiter (Security hardening)
      {DataDiode.RateLimiter, []},

      # 2. Environmental Monitoring (NEW for harsh environments)
      {DataDiode.EnvironmentalMonitor, []},

      # 3. Power Monitoring (NEW for harsh environments)
      {DataDiode.PowerMonitor, []},

      # 4. Memory Guard (NEW for harsh environments)
      {DataDiode.MemoryGuard, []},

      # 5. System Monitoring
      {DataDiode.SystemMonitor, []},

      # 6. Connection Rate Limiter (prevent DoS on accept loop)
      {DataDiode.ConnectionRateLimiter, []},

      # 7. Service 1: TCP Listener (S1)
      %{
        id: DataDiode.S1.Listener,
        start: {DataDiode.S1.Listener, :start_link, []},
        type: :worker
      },

      # 8. Service 1: UDP Listener (S1)
      {DataDiode.S1.UDPListener, []},

      # 9. Service 1: TCP Handler Supervisor (Dynamic)
      %{
        id: DataDiode.S1.HandlerSupervisor,
        start: {DataDiode.S1.HandlerSupervisor, :start_link, []},
        type: :supervisor
      },

      # 10. Service 1: Encapsulator (S1 Worker)
      %{
        id: DataDiode.S1.Encapsulator,
        start: {DataDiode.S1.Encapsulator, :start_link, []},
        type: :worker
      },

      # 11. Service 1: Heartbeat Generator
      {DataDiode.S1.Heartbeat, []},

      # 12. Service 2: Heartbeat Monitor
      {DataDiode.S2.HeartbeatMonitor, []},

      # 13. Service 2: UDP Listener (S2)
      %{
        id: DataDiode.S2.Listener,
        start: {DataDiode.S2.Listener, :start_link, []},
        type: :worker
      },

      # 14. Service 2: Async Task Supervisor
      # OT Hardening: Limit concurrent processing tasks
      {Task.Supervisor, name: DataDiode.S2.TaskSupervisor, max_children: 200},

      # 15. Network Interface Monitoring (NEW for harsh environments)
      {DataDiode.NetworkGuard, []},

      # 16. Autonomous Maintenance (Enhanced for harsh environments)
      {DataDiode.DiskCleaner, []},

      # 17. Hardware Watchdog Monitoring
      {DataDiode.Watchdog, []}
    ]

    # Add Health API only in production to avoid port conflicts during tests.
    # Mix is not bundled in a release, so the environment has to be resolved at
    # compile time: calling Mix.env/0 here crashed the release at boot.
    children =
      if @env == :prod do
        if is_nil(Application.get_env(:data_diode, :health_api_auth_token)) do
          Logger.warning(
            "HealthAPI: no HEALTH_API_TOKEN configured — POST /api/restart and /api/shutdown are disabled"
          )
        end

        children ++
          [
            {Plug.Cowboy,
             scheme: :http,
             plug: DataDiode.HealthAPI,
             options: DataDiode.HealthAPI.cowboy_options()}
          ]
      else
        children
      end

    # Define the supervision strategy: :one_for_one
    # Harsh environment: Increased restart tolerance
    opts = [
      strategy: :one_for_one,
      name: DataDiode.Supervisor,
      # Increased from 20 for harsh environments
      max_restarts: 50,
      # Extended window from 5 seconds
      max_seconds: 10
    ]

    # Start the supervisor with the defined children
    Supervisor.start_link(children, opts)
  end

  # Setup log rotation for harsh environments
  @spec setup_log_rotation() :: :ok
  defp setup_log_rotation do
    log_dir = Path.join([Application.app_dir(:data_diode), "log"])
    File.mkdir_p!(log_dir)

    # Configure logger to use file with rotation
    config = [
      path: Path.join(log_dir, "data_diode.log"),
      level: :info,
      rotate: :daily,
      # Keep 90 days of logs for harsh environments
      keep: 90
    ]

    Application.put_env(:logger, :backends, [:console, {LoggerFileBackend, :error_log}])
    Application.put_env(:logger, :error_log, config)
  end
end
