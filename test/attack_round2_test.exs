defmodule DataDiode.AttackRound2Test do
  @moduledoc """
  Red-team round 2 — resource exhaustion on both sides of the diode.

  Round 1 covered credentials, binds and the S1 packet path. This round asks a
  different question: what can an attacker who can reach a port make the node
  *spend*? A diode is a single-purpose appliance on constrained hardware, so
  every unbounded resource is a denial of service against the data path itself.

    R14 - S1 TCP handlers have no idle timeout: 100 silent sockets exhaust the
          DynamicSupervisor's max_children and block every legitimate PLC
          connection, indefinitely.
    R15 - S2 ingest has no rate limit and no payload cap: every datagram spawns
          a task and is written to disk, so a sender fills the storage volume.
    R16 - GET /api/health forks `df` and `uptime` on every request with no
          authentication and no cache: a 10 rps monitor loop means 10 processes
          per second, forever.
  """
  use ExUnit.Case, async: false

  import Mox
  import Plug.Test
  import Plug.Conn

  alias DataDiode.HealthAPI
  alias DataDiode.Metrics
  alias DataDiode.S1.TCPHandler
  alias DataDiode.S2.DecapsulatorMock
  alias DataDiode.S2.Listener

  @opts HealthAPI.init([])

  setup do
    Application.ensure_all_started(:data_diode)
    :ok = set_mox_global()

    on_exit(fn ->
      Application.delete_env(:data_diode, :s1_idle_timeout_ms)
      Application.delete_env(:data_diode, :s2_max_packets_per_second)
      Application.delete_env(:data_diode, :s2_max_payload_bytes)
      Application.delete_env(:data_diode, :decapsulator)
      Application.delete_env(:data_diode, :s2_port)
      Application.delete_env(:data_diode, :health_cache_ttl_ms)
      Application.delete_env(:data_diode, :decapsulator)
      Application.delete_env(:data_diode, :encapsulator)
    end)

    :ok
  end

  # ── R14 ──────────────────────────────────────────────────────────────────
  # An attacker opens 100 connections and sends nothing. Each connection owns a
  # DynamicSupervisor child (max_children: 100) and the handler has no timer, so
  # the pool never drains and legitimate PLC traffic is refused forever.
  describe "R14: S1 TCP idle connections" do
    test "a connection that never sends data is closed after the idle timeout" do
      {client, server_socket, listen} = tcp_pair()
      on_exit(fn -> :gen_tcp.close(listen) end)

      start_supervised!({TCPHandler, {server_socket, idle_timeout_ms: 150}})

      # The client must observe the peer closing rather than waiting forever.
      assert {:error, :closed} = :gen_tcp.recv(client, 0, 1_500)
      :gen_tcp.close(client)
    end

    test "a connection that keeps sending within the timeout is not closed" do
      {client, server_socket, listen} = tcp_pair()
      on_exit(fn -> :gen_tcp.close(listen) end)

      Application.put_env(:data_diode, :encapsulator, DataDiode.S1.EncapsulatorMock)

      expect(DataDiode.S1.EncapsulatorMock, :encapsulate_and_send, 3, fn _ip, _port, _data ->
        :ok
      end)

      pid = start_supervised!({TCPHandler, {server_socket, idle_timeout_ms: 400}})
      # The socket's controlling process is whoever called accept/start; hand it
      # over as the listener does, or the {:tcp, ...} messages go to the test
      # process and the handler looks idle.
      :ok = :gen_tcp.controlling_process(server_socket, pid)

      # Three sends spaced 150ms apart: each resets the idle clock, so the
      # connection must survive past the 400ms timeout.
      for _ <- 1..3 do
        :ok = :gen_tcp.send(client, "modbus")
        Process.sleep(150)
      end

      assert {:error, :timeout} = :gen_tcp.recv(client, 0, 50)
      :gen_tcp.close(client)
    end
  end

  # ── R15 ──────────────────────────────────────────────────────────────────
  # Any host that can reach the S2 UDP port makes the node spawn a task and
  # write a file per datagram, with no rate limit and no size cap.
  describe "R15: S2 ingest bounds" do
    test "frames beyond the configured rate are dropped and counted" do
      Application.put_env(:data_diode, :decapsulator, DecapsulatorMock)
      Application.put_env(:data_diode, :s2_port, 0)
      Application.put_env(:data_diode, :s2_max_packets_per_second, 3)

      counter = :counters.new(1, [:atomics])

      stub(DecapsulatorMock, :process_packet, fn _packet ->
        :counters.add(counter, 1, 1)
        :ok
      end)

      if Process.whereis(Metrics), do: Metrics.reset_stats()

      {:ok, pid} = Listener.start_link(name: :s2_rate_limit_test)
      {:ok, port} = pid |> :sys.get_state() |> Map.fetch!(:socket) |> :inet.port()

      frame = frame(<<10, 0, 0, 90>>, 1234, "Important Command")
      {:ok, sender} = :gen_udp.open(0, [:binary])

      # 10 frames against a limit of 3/second.
      for _ <- 1..10 do
        :ok = :gen_udp.send(sender, {127, 0, 0, 1}, port, frame)
      end

      # Wait for the listener to drain its mailbox, then let tasks settle.
      :sys.get_state(pid)
      Process.sleep(100)

      assert :counters.get(counter, 1) == 3
      assert Metrics.get_stats().rejection_reasons["s2_rate_limit"] >= 7

      :gen_udp.close(sender)
      GenServer.stop(pid)
    end

    test "an oversized frame is dropped before it reaches storage" do
      Application.put_env(:data_diode, :decapsulator, DecapsulatorMock)
      Application.put_env(:data_diode, :s2_port, 0)
      Application.put_env(:data_diode, :s2_max_payload_bytes, 1_024)

      test_pid = self()

      stub(DecapsulatorMock, :process_packet, fn packet ->
        send(test_pid, {:processed, packet})
      end)

      {:ok, pid} = Listener.start_link(name: :s2_payload_cap_test)
      {:ok, port} = pid |> :sys.get_state() |> Map.fetch!(:socket) |> :inet.port()
      {:ok, sender} = :gen_udp.open(0, [:binary])

      # 4KB of payload — over the 1KB cap.
      big = frame(<<10, 0, 0, 90>>, 1234, :binary.copy("A", 4_000))
      small = frame(<<10, 0, 0, 90>>, 1234, "ok")

      :ok = :gen_udp.send(sender, {127, 0, 0, 1}, port, big)
      :ok = :gen_udp.send(sender, {127, 0, 0, 1}, port, small)

      assert_receive {:processed, ^small}, 1_000
      refute_receive {:processed, ^big}, 200

      :gen_udp.close(sender)
      GenServer.stop(pid)
    end
  end

  # ── R16 ──────────────────────────────────────────────────────────────────
  # /api/health runs `df` and `uptime` per request, unauthenticated. A monitor
  # polling it at a few rps forks a process several times a second forever, on
  # the same box that has to keep the one-way data path alive.
  describe "R16: health endpoint cost per request" do
    test "repeated health requests within the TTL reuse one sample" do
      Application.put_env(:data_diode, :health_cache_ttl_ms, 1_000)
      HealthAPI.reset_health_cache()

      first = health_json()
      second = health_json()

      assert first["timestamp"] == second["timestamp"],
             "each request re-ran the probes: #{inspect({first["timestamp"], second["timestamp"]})}"
    end

    test "a sample older than the TTL is refreshed" do
      Application.put_env(:data_diode, :health_cache_ttl_ms, 50)
      HealthAPI.reset_health_cache()

      first = health_json()
      Process.sleep(120)
      second = health_json()

      refute first["timestamp"] == second["timestamp"]
    end
  end

  # ── Helpers ──────────────────────────────────────────────────────────────

  defp health_json do
    conn = conn(:get, "/api/health") |> HealthAPI.call(@opts)
    assert conn.status == 200
    assert {:ok, json} = Jason.decode(conn.resp_body)
    json
  end

  defp tcp_pair do
    {:ok, listen} = :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true])
    {:ok, port} = :inet.port(listen)
    {:ok, client} = :gen_tcp.connect(~c"127.0.0.1", port, [:binary, active: false])
    {:ok, server_socket} = :gen_tcp.accept(listen, 1_000)
    {client, server_socket, listen}
  end

  defp frame(src_ip, port, payload) do
    header = src_ip <> <<port::16>> <> payload
    header <> <<:erlang.crc32(header)::32>>
  end
end
