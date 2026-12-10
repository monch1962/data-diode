defmodule DataDiode.S1.TCPHandler do
  @moduledoc """
  Handles an individual TCP client connection on Service 1.
  Passes received data to the Encapsulator.
  """
  use GenServer, restart: :temporary
  require Logger

  alias DataDiode.ConfigHelpers

  @type state :: %{
          socket: :gen_tcp.socket(),
          src_ip: String.t(),
          src_port: non_neg_integer(),
          idle_timeout_ms: non_neg_integer(),
          idle_timer: reference() | nil,
          packets_this_second: non_neg_integer(),
          last_quota_refill: integer(),
          per_connection_rate_limit: non_neg_integer()
        }

  # 1MB
  @max_packet_size 1_000_000

  # --------------------------------------------------------------------------
  # API
  # --------------------------------------------------------------------------

  @spec start_link(:gen_tcp.socket() | {:gen_tcp.socket(), keyword()}) :: GenServer.on_start()
  def start_link(socket) when is_port(socket), do: start_link({socket, []})

  def start_link({_socket, _opts} = args) do
    GenServer.start_link(__MODULE__, args)
  end

  # --------------------------------------------------------------------------
  # GenServer Callbacks
  # --------------------------------------------------------------------------

  @impl true
  @spec init(:gen_tcp.socket() | {:gen_tcp.socket(), keyword()}) :: {:ok, state()}
  def init(socket) when is_port(socket), do: init({socket, []})

  def init({socket, opts}) do
    idle_timeout_ms = Keyword.get(opts, :idle_timeout_ms, ConfigHelpers.s1_idle_timeout_ms())
    # V3 FIX: Per-connection rate limit (100 packets/sec per connection)
    per_conn_limit = Keyword.get(opts, :per_connection_rate_limit, 100)
    # Start in passive mode, then activate.
    send(self(), :activate)

    {:ok,
     %{
       socket: socket,
       src_ip: "unknown",
       src_port: 0,
       idle_timeout_ms: idle_timeout_ms,
       idle_timer: nil,
       packets_this_second: 0,
       last_quota_refill: System.monotonic_time(:second),
       per_connection_rate_limit: per_conn_limit
     }}
  end

  @impl true
  @spec handle_info(:activate, state()) :: {:noreply, state()} | {:stop, :normal, state()}
  def handle_info(:activate, %{socket: socket} = state) do
    # Resolve source info once
    {src_ip, src_port} =
      case :inet.peername(socket) do
        {:ok, {ip, port}} -> {to_string(:inet.ntoa(ip)), port}
        _ -> {"unknown", 0}
      end

    case :inet.setopts(socket, active: :once) do
      :ok ->
        {:noreply, %{state | src_ip: src_ip, src_port: src_port, idle_timer: arm(state)}}

      {:error, reason} ->
        Logger.info("S1: Failed to activate handler: #{inspect(reason)}")
        :gen_tcp.close(socket)
        {:stop, :normal, state}
    end
  end

  @impl true
  @spec handle_info({:tcp, :gen_tcp.socket(), binary()}, state()) :: {:noreply, state()}
  def handle_info({:tcp, socket, data}, state) do
    if byte_size(data) > @max_packet_size do
      Logger.warning(
        "S1: Dropping oversized packet (#{byte_size(data)} bytes) from #{state.src_ip}"
      )
      :inet.setopts(socket, active: :once)
      {:noreply, %{state | idle_timer: arm(state)}}
    else
      # V3 FIX: Check per-connection rate limit
      state = refill_quota_if_needed(state)
      
      if state.packets_this_second >= state.per_connection_rate_limit do
        Logger.warning(
          "S1: Per-connection rate limit exceeded for #{state.src_ip}:#{state.src_port}"
        )
        :inet.setopts(socket, active: :once)
        {:noreply, %{state | idle_timer: arm(state)}}
      else
        Logger.debug("S1: Processing #{byte_size(data)} bytes from #{state.src_ip}.")
        # Delegate to encapsulator
        target = encapsulator()

        if is_atom(target) and function_exported?(target, :encapsulate_and_send, 3) do
          target.encapsulate_and_send(state.src_ip, state.src_port, data)
        else
          GenServer.cast(target, {:send, state.src_ip, state.src_port, data})
        end

        # Increment per-connection counter
        new_state = %{state | packets_this_second: state.packets_this_second + 1}
        :inet.setopts(socket, active: :once)
        # Data arrived, so the connection is in use: restart the idle clock.
        {:noreply, %{new_state | idle_timer: arm(new_state)}}
      end
    end
  end
    {:noreply, %{state | idle_timer: arm(state)}}
  end

  # A connection that sends nothing still holds one of the supervisor's handler
  # slots (max_children: 100). Without this timer a handful of silent sockets
  # takes the diode's ingress offline permanently.
  @impl true
  @spec handle_info(:idle_timeout, state()) :: {:stop, :normal, state()}
  def handle_info(:idle_timeout, state) do
    Logger.info(
      "S1: Closing idle connection from #{state.src_ip}:#{state.src_port} " <>
        "after #{state.idle_timeout_ms}ms without data"
    )

    :gen_tcp.close(state.socket)
    {:stop, :normal, %{state | idle_timer: nil}}
  end

  @impl true
  @spec handle_info({:tcp_closed, :gen_tcp.socket()}, state()) :: {:stop, :normal, state()}
  def handle_info({:tcp_closed, _socket}, state) do
    Logger.info("S1: Connection closed by #{state.src_ip}:#{state.src_port}")
    {:stop, :normal, state}
  end

  @impl true
  @spec handle_info({:tcp_error, :gen_tcp.socket(), term()}, state()) ::
          {:stop, :shutdown, state()}
  def handle_info({:tcp_error, _socket, reason}, state) do
    Logger.error("S1: TCP error for #{state.src_ip}: #{inspect(reason)}")
    {:stop, :shutdown, state}
  end

  @impl true
  @spec handle_info(term(), state()) :: {:noreply, state()}
  def handle_info(msg, state) do
    Logger.debug("S1: TCPHandler received unexpected message: #{inspect(msg)}")
    {:noreply, state}
  end

  @impl true
  def terminate(reason, %{socket: socket, src_ip: src_ip, src_port: src_port}) do
    # Graceful shutdown
    case reason do
      :normal ->
        Logger.debug("S1: Gracefully shutting down connection from #{src_ip}:#{src_port}")

      :shutdown ->
        Logger.info("S1: Gracefully shutting down connection from #{src_ip}:#{src_port}")

      _ ->
        Logger.warning(
          "S1: Terminating handler for #{src_ip}:#{src_port}, reason: #{inspect(reason)}"
        )
    end

    # Try to send FIN to allow graceful shutdown
    try do
      :gen_tcp.shutdown(socket, :write)
      # Small delay to allow ACK
      Process.sleep(100)
    rescue
      _ -> :ok
    end

    # Close the socket
    :gen_tcp.close(socket)
    :ok
  end

  def terminate(_reason, _state) do
    :ok
  end

  defp encapsulator do
    Application.get_env(:data_diode, :encapsulator, DataDiode.S1.Encapsulator)
  end

  # V3 FIX: Refill per-connection rate limit quota every second
  defp refill_quota_if_needed(state) do
    now = System.monotonic_time(:second)

    if now > state.last_quota_refill do
      # One second has elapsed, reset per-connection quota
      %{state |
        packets_this_second: 0,
        last_quota_refill: now
      }
    else
      state
    end
  end

  # (Re)arms the idle timer, cancelling the previous one. A zero or negative
  # timeout disables the watchdog, which is why the guard is explicit.
  defp arm(%{idle_timer: timer, idle_timeout_ms: timeout}) do
    if is_reference(timer), do: Process.cancel_timer(timer)

    if is_integer(timeout) and timeout > 0 do
      Process.send_after(self(), :idle_timeout, timeout)
    else
      nil
    end
  end
end
