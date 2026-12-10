defmodule DataDiode.S2.Listener do
  @moduledoc """
  Listener for Service 2, waiting for encapsulated UDP packets from Service 1.

  Ingress is bounded before any work is done: a datagram costs a task spawn and
  a file write, so an unbounded sender can fill the storage volume and exhaust
  the task supervisor. Two limits apply here, cheaply, in the listener itself:

    * a global token bucket (`:s2_max_packets_per_second`) bounding packets per
      second, since the only peer is the S1 appliance and there is no per-source
      accounting to do;
    * a payload cap (`:s2_max_payload_bytes`) applied before dispatch.

  Both are counted in `Metrics.rejection_reasons/0` so an operator can see the
  node dropping traffic rather than inferring it from missing data.
  """
  use GenServer
  require Logger

  alias DataDiode.ConfigHelpers
  alias DataDiode.Metrics
  alias DataDiode.NetworkHelpers

  defstruct [:socket, :limit, :tokens, :last_refill_ms, :max_payload_bytes]

  @type state :: %__MODULE__{
          socket: :gen_udp.socket(),
          limit: non_neg_integer(),
          tokens: number(),
          last_refill_ms: integer(),
          max_payload_bytes: pos_integer()
        }

  @spec start_link(keyword()) :: :ignore | {:error, any()} | {:ok, pid()}
  def start_link(opts \\ []) do
    GenServer.start_link(__MODULE__, :ok, Keyword.put_new(opts, :name, __MODULE__))
  end

  @doc """
  Resolves the UDP listen port for Service 2.
  """
  @spec resolve_listen_port() :: {:ok, non_neg_integer()} | {:error, {:invalid_port, any()}}
  def resolve_listen_port do
    NetworkHelpers.validate_port(ConfigHelpers.s2_port())
  end

  @impl true
  def init(:ok) do
    with {:ok, listen_port} <- resolve_listen_port(),
         {:ok, socket} <- :gen_udp.open(listen_port, udp_options()) do
      Logger.info("S2: Starting UDP Listener on port #{listen_port}...")
      {:ok, new_state(socket)}
    else
      {:error, {:invalid_port, port_str}} ->
        Logger.error("S2: Invalid value for LISTEN_PORT: \"#{port_str}\". Exiting.")
        {:stop, :invalid_port_value}

      {:error, reason} ->
        Logger.error("S2: Failed to open UDP socket: #{inspect(reason)}")
        {:stop, reason}
    end
  end

  @impl true
  def handle_info({:udp, _socket, _ip, _port, data}, %__MODULE__{} = state) do
    state = refill(state)

    state =
      cond do
        byte_size(data) > state.max_payload_bytes ->
          reject(state, "payload_too_large", "payload of #{byte_size(data)} bytes")

        state.tokens < 1 ->
          reject(state, "s2_rate_limit", "over #{state.limit} packets/second")

        true ->
          dispatch(data)
          %{state | tokens: state.tokens - 1}
      end

    # Re-arm socket for next packet
    :ok = :inet.setopts(state.socket, active: :once)
    {:noreply, state}
  end

  @impl true
  def handle_info({:udp_closed, socket}, %__MODULE__{} = state) do
    Logger.error("S2: UDP Listener socket closed unexpectedly. Terminating.")
    {:stop, :udp_closed, %{state | socket: socket}}
  end

  @impl true
  def handle_info({:udp_passive, _socket}, %__MODULE__{} = state) do
    # Explicitly re-arm if we hit passive limit
    :ok = :inet.setopts(state.socket, active: :once)
    {:noreply, state}
  end

  @impl true
  def handle_info({:udp_error, _socket, reason}, %__MODULE__{} = state) do
    Logger.error("S2: UDP socket error: #{inspect(reason)}")
    {:stop, reason, state}
  end

  @impl true
  def handle_info(msg, %__MODULE__{} = state) do
    Logger.warning("S2: Received unexpected message: #{inspect(msg)}")
    {:noreply, state}
  end

  @doc false
  # Helper to define UDP socket options
  @spec udp_options() :: [:gen_udp.option()]
  def udp_options do
    NetworkHelpers.udp_listen_options(ConfigHelpers.s2_ip())
  end

  # --------------------------------------------------------------------------
  # Helpers
  # --------------------------------------------------------------------------

  defp new_state(socket) do
    limit = ConfigHelpers.s2_max_packets_per_second()

    %__MODULE__{
      socket: socket,
      limit: limit,
      tokens: limit,
      last_refill_ms: System.monotonic_time(:millisecond),
      max_payload_bytes: ConfigHelpers.s2_max_payload_bytes()
    }
  end

  # Token bucket refilled by elapsed time. A zero limit means "unlimited" is NOT
  # accepted: an operator who sets 0 gets an ingress that refuses everything
  # rather than one that accepts everything, because the failure direction for a
  # diode must be closed.
  defp refill(%__MODULE__{limit: limit} = state) when limit <= 0, do: %{state | tokens: 0}

  defp refill(%__MODULE__{} = state) do
    now = System.monotonic_time(:millisecond)
    elapsed = max(now - state.last_refill_ms, 0)

    tokens =
      min(state.limit, state.tokens + elapsed * state.limit / 1000)

    %{state | tokens: tokens, last_refill_ms: now}
  end

  defp dispatch(data) do
    # Heavy processing offloaded to Task to keep listener responsive
    case Task.Supervisor.start_child(DataDiode.S2.TaskSupervisor, fn ->
           decapsulator().process_packet(data)
         end) do
      {:ok, _pid} ->
        :ok

      {:error, reason} ->
        Metrics.inc_errors()
        Logger.error("S2: Failed to spawn processing task: #{inspect(reason)}. Packet dropped.")
    end
  end

  # Drops are counted by reason; the log line is at debug because a rate-limited
  # attacker controls how many of them there are.
  defp reject(state, reason, detail) do
    Metrics.inc_errors(reason)
    Logger.debug("S2: dropped packet (#{detail})")
    state
  end

  defp decapsulator do
    Application.get_env(:data_diode, :decapsulator, DataDiode.S2.Decapsulator)
  end
end
