defmodule DataDiode.SecurityAttackTest do
  alias DataDiode.Metrics
  alias DataDiode.RateLimiter
  alias DataDiode.S1.Encapsulator
  alias DataDiode.S2.Decapsulator

  @moduledoc """
  Security Attack Simulation Suite mapped to MITRE ATT&CK Techniques.
  Verifies robustness against malicious scenarios.
  """
  use ExUnit.Case, async: false
  import ExUnit.CaptureLog
  require Logger

  setup do
    Application.ensure_all_started(:data_diode)
    Encapsulator.set_rate_limit(1000)

    # Reset RateLimiter state for common test IPs to avoid test pollution
    ["1.2.3.4", "10.0.0.1", "1.1.1.1"]
    |> Enum.each(fn ip -> RateLimiter.reset_ip(ip) end)

    # The encapsulator is a single global GenServer, so a flood test can still
    # have casts in its mailbox when the next test starts counting. Flush them
    # before any test resets or reads the metrics.
    drain_encapsulator()

    on_exit(fn ->
      # Clean up environment to avoid polluting other tests
      Application.delete_env(:data_diode, :protocol_allow_list)
      Application.delete_env(:data_diode, :s1_port)
      Application.delete_env(:data_diode, :s2_port)
      Application.delete_env(:data_diode, :max_packets_per_sec)

      # Reset metrics to clean state
      if Process.whereis(Metrics) do
        Metrics.reset_stats()
      end
    end)

    :ok
  end

  # Fixed sleeps are not a synchronisation primitive: under load the GenServer
  # cast has not been processed yet and the counters read zero. Poll the
  # condition with a deadline instead, so a slow machine waits and a real
  # regression still fails.
  defp drain_encapsulator do
    case Process.whereis(Encapsulator) do
      nil -> :ok
      pid -> :sys.get_state(pid)
    end
  end

  defp wait_until(fun, timeout_ms \\ 2_000, step_ms \\ 25) do
    deadline = System.monotonic_time(:millisecond) + timeout_ms
    do_wait_until(fun, deadline, step_ms)
  end

  defp do_wait_until(fun, deadline, step_ms) do
    cond do
      fun.() ->
        :ok

      System.monotonic_time(:millisecond) >= deadline ->
        :timeout

      true ->
        Process.sleep(step_ms)
        do_wait_until(fun, deadline, step_ms)
    end
  end

  # -------------------------------------------------------------------------
  # T1071: Standard Application Layer Protocol
  # Attack: Adversary attempts to use unauthorized protocol (e.g., HTTP) to command system.
  # Defense: Protocol Guarding (DPI)
  # -------------------------------------------------------------------------
  test "MITRE T1071: Protocol Impersonation (Blocked)" do
    # 1. Defense Configuration: Allow ONLY :modbus
    Application.put_env(:data_diode, :protocol_allow_list, [:modbus])

    drain_encapsulator()
    Metrics.reset_stats()

    # 2. Attack: Send "HTTP" payload (Should be BLOCKED)
    # HTTP "GET /" does not match Modbus signature (bytes 2,3 = 0x0000)
    http_payload = "GET /admin HTTP/1.1\r\n\r\n"
    Encapsulator.encapsulate_and_send("1.2.3.4", 1234, http_payload)

    # Verify blocked *for the right reason*: the payload was rejected by the
    # protocol allow-list, and nothing was forwarded. Asserting on the global
    # error_count instead makes this test fail whenever any other component
    # (S2 ingest, a stale task supervisor) counts an unrelated error.
    assert :ok =
             wait_until(fn ->
               Metrics.get_stats().rejection_reasons["protocol_not_allowed"] == 1
             end)

    assert Metrics.get_stats().packets_forwarded == 0

    # 3. Legitimate Traffic: Send Modbus Payload (Should be ALLOWED)
    # Modbus TCP: TransID(2), ProtoID=0x0000, Len(2), Unit(1), Func(1)
    modbus_payload = <<0x01, 0x01, 0x00, 0x00, 0x00, 0x06, 0x01, 0x03, 0x00, 0x00, 0x00, 0x01>>
    Encapsulator.encapsulate_and_send("1.2.3.4", 1234, modbus_payload)

    # Verify Allowed (Packet count 1, Error count still 1)
    assert :ok = wait_until(fn -> Metrics.get_stats().packets_forwarded == 1 end)

    stats2 = Metrics.get_stats()
    assert stats2.packets_forwarded == 1
    assert stats2.rejection_reasons["protocol_not_allowed"] == 1
  end

  # -------------------------------------------------------------------------
  # T1499: Endpoint Denial of Service
  # Attack: Adversary floods the service to exhaust resources or network bandwidth.
  # Defense: Token Bucket Rate Limiting
  # -------------------------------------------------------------------------
  test "MITRE T1499: DoS Flooding (Rate Limited)" do
    # 1. Defense Configuration: Low Rate Limit
    Encapsulator.set_rate_limit(5)

    # Start metrics to capture the drop API call
    Metrics.reset_stats()

    # 2. Attack: Send 100 packets rapidly (Limit is 5, so MUST drop)
    logs =
      capture_log(fn ->
        Enum.each(1..100, fn i ->
          Encapsulator.encapsulate_and_send("1.2.3.4", 1234, "FLOOD_#{i}")
        end)

        # Allow processing
        Process.sleep(100)
      end)

    # Wait a bit more for metrics to update asynchronously
    Process.sleep(50)

    # 3. Verification: Check METRICS instead of logs
    # Because logs are probabilistic (1% chance), we can't assert log presence reliably.
    # But Metrics.inc_errors() is called every time.

    stats = Metrics.get_stats()
    assert stats.error_count > 0
  end

  # -------------------------------------------------------------------------
  # T1565: Data Manipulation
  # Attack: Adversary modifies data in transit (integrity violation).
  # Defense: CRC32 Checksum Verification
  # -------------------------------------------------------------------------
  test "MITRE T1565: Data Manipulation (Integrity Check)" do
    # Ensure clean Metrics start
    Metrics.reset_stats()

    # 1. Prepare Valid Packet
    payload = "Important Command"
    ip = <<10, 0, 0, 1>>
    port = <<100::16>>
    header_payload = ip <> port <> payload

    # 2. Attack: Generate INVALID Checksum (Corrupted)
    fake_checksum = <<0xDEADBEEF::32>>
    malicious_packet = header_payload <> fake_checksum

    # 3. Injection: Feed to Decapsulator
    # 4. Verification: Logic rejects it
    assert {:error, :integrity_check_failed} =
             Decapsulator.process_packet(malicious_packet)
  end
end
