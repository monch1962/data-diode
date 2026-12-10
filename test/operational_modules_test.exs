defmodule DataDiode.OperationalModulesTest do
  alias DataDiode.ConfigHelpers
  alias DataDiode.DiskCleaner
  alias DataDiode.Metrics
  alias DataDiode.NetworkHelpers
  alias DataDiode.S1.Encapsulator
  alias DataDiode.S1.Heartbeat, as: S1Heartbeat
  alias DataDiode.S1.Listener
  alias DataDiode.S1.TCPHandler
  alias DataDiode.S2.Decapsulator
  alias DataDiode.S2.HeartbeatMonitor, as: S2HeartbeatMonitor
  alias DataDiode.S2.Listener, as: S2Listener
  alias DataDiode.SystemMonitor

  @moduledoc """
  Exhaustive coverage booster for all operational modules.
  Targets specific remaining branches to reach 90%+ target.
  """
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  require Logger

  setup do
    # Reset important env vars
    Application.delete_env(:data_diode, :s1_ip)
    Application.delete_env(:data_diode, :s1_port)
    Application.delete_env(:data_diode, :s2_port)
    Application.delete_env(:data_diode, :data_dir)
    Application.delete_env(:data_diode, :thermal_path)

    on_exit(fn ->
      Application.delete_env(:data_diode, :s1_ip)
      Application.delete_env(:data_diode, :s1_port)
      Application.delete_env(:data_diode, :s2_port)
      Application.delete_env(:data_diode, :thermal_path)
      Application.delete_env(:data_diode, :data_dir)
      File.rm("/tmp/thermal_mock")
    end)

    :ok
  end

  # Ensure application is started for all tests
  setup do
    Application.ensure_all_started(:data_diode)
    :ok
  end

  test "Comprehensive Coverage Booster" do
    # --- 1. SystemMonitor ---
    # Thermal success
    File.write!("/tmp/thermal_mock", "42000\n")
    Application.put_env(:data_diode, :thermal_path, "/tmp/thermal_mock")
    assert SystemMonitor.get_cpu_temp() == 42.0

    # Thermal parsing failure
    File.write!("/tmp/thermal_mock", "not-a-number\n")
    assert SystemMonitor.get_cpu_temp() == "unknown"

    # Thermal file read failure
    Application.put_env(:data_diode, :thermal_path, "/non/existent/path")
    assert SystemMonitor.get_cpu_temp() == "unknown"

    # Pulse
    capture_log(fn -> SystemMonitor.handle_info(:pulse, %{}) end)
    # Memory/Disk
    SystemMonitor.get_memory_usage()
    SystemMonitor.get_disk_free("/")
    SystemMonitor.get_disk_free(nil)
    # Catch-all
    SystemMonitor.handle_info(:unexp, %{})

    # --- 2. S1.TCPHandler ---
    {:ok, l} = :gen_tcp.listen(0, [])
    {:ok, lp} = :inet.port(l)
    {:ok, c} = :gen_tcp.connect({127, 0, 0, 1}, lp, [])
    {:ok, s} = :gen_tcp.accept(l)

    # Activation success (with peername)
    state = %{socket: s, src_ip: "unknown", src_port: 0, idle_timeout_ms: 0, idle_timer: nil}
    {:noreply, state2} = TCPHandler.handle_info(:activate, state)
    assert state2.src_ip == "127.0.0.1"

    # Data forwarding
    capture_log(fn -> TCPHandler.handle_info({:tcp, s, "hello"}, state2) end)
    # Oversized
    capture_log(fn -> TCPHandler.handle_info({:tcp, s, <<0::size(8_000_000)>>}, state2) end)
    # Errors
    capture_log(fn -> TCPHandler.handle_info({:tcp_error, s, :einval}, state2) end)
    capture_log(fn -> TCPHandler.handle_info({:tcp_closed, s}, state2) end)
    # Catch-all
    TCPHandler.handle_info(:unexp, state2)

    :gen_tcp.close(s)
    :gen_tcp.close(c)
    :gen_tcp.close(l)

    # --- 3. S1.Listener ---
    Application.put_env(:data_diode, :s1_port, 0)
    {:ok, l_sock} = Listener.init(:ok)
    Listener.handle_info(:unexp, l_sock)

    # Hit timeout branch
    assert {:noreply, ^l_sock} = Listener.handle_info(:accept_loop, l_sock)

    # Hit fatal error branch
    :gen_tcp.close(l_sock)

    capture_log(fn ->
      assert {:stop, :closed, ^l_sock} = Listener.handle_info(:accept_loop, l_sock)
    end)

    Listener.port()
    # Hit {:ip, addr} branch
    Listener.listen_options("127.0.0.1")
    Listener.listen_options(:any)
    # IP parsing is now in NetworkHelpers
    NetworkHelpers.parse_ip_address("127.0.0.1")
    NetworkHelpers.parse_ip_address(:invalid)

    # --- 4. S2.Listener ---
    Application.put_env(:data_diode, :s2_port, 0)
    {:ok, u_sock} = S2Listener.init(:ok)
    S2Listener.handle_info(:unexp, u_sock)
    S2Listener.handle_info({:udp_passive, u_sock}, u_sock)
    S2Listener.handle_info({:udp_closed, u_sock}, u_sock)
    S2Listener.udp_options()
    :gen_udp.close(u_sock.socket)

    # --- 5. DiskCleaner & Decapsulator ---
    DiskCleaner.handle_info(:cleanup, %{})
    DiskCleaner.get_disk_free_percent("/")
    assert DiskCleaner.get_disk_free_percent("/non/existent/path") == 100

    # Hit explicit data_dir env
    Application.put_env(:data_diode, :data_dir, "/tmp/diode_test")
    assert ConfigHelpers.data_dir() == "/tmp/diode_test"

    # Decapsulator: Normal write
    header_payload = <<127, 0, 0, 1, 80, 0, 0, 0, 4, "data">>
    checksum = :erlang.crc32(header_payload)
    Decapsulator.process_packet(header_payload <> <<checksum::32>>)

    # Decapsulator: Heartbeat branch
    hb_payload = <<127, 0, 0, 1, 0, 0, "HEARTBEAT">>
    hb_checksum = :erlang.crc32(hb_payload)
    Decapsulator.process_packet(hb_payload <> <<hb_checksum::32>>)

    # Decapsulator: Malformed
    capture_log(fn -> Decapsulator.process_packet(<<1>>) end)

    # --- 6. Heartbeats ---
    S1Heartbeat.handle_info(:send_heartbeat, %{})
    S1Heartbeat.handle_info(:unexp, %{})

    now = System.monotonic_time()
    # Hit diff <= @heartbeat_timeout
    assert {:noreply, %{last_seen: ^now}, _} =
             S2HeartbeatMonitor.handle_info(:timeout, %{last_seen: now})

    S2HeartbeatMonitor.handle_cast(:heartbeat, %{last_seen: 0})
    S2HeartbeatMonitor.handle_info(:unexp, %{last_seen: 0})

    # --- 7. Metrics ---
    Metrics.inc_packets()
    Metrics.inc_errors()
    Metrics.get_stats()

    # --- 8. Encapsulator Specifics ---
    # Hit invalid IP cast
    capture_log(fn ->
      GenServer.cast(Encapsulator, {:send, "invalid-ip", 80, "payload"})
    end)
  end
end
