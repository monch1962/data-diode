defmodule DataDiode.AttackRound1Test do
  @moduledoc """
  R1-R9: adversarial review of the diode's two externally reachable surfaces —
  the HTTP health/control API and the S1 ingress pipeline — plus the state
  machines that sit behind them.

  Each test describes what an attacker (or a hostile network peer) can do today.
  They are expected to FAIL until the corresponding defense lands.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog
  import Plug.Conn, only: [put_req_header: 3]
  import Plug.Test

  alias DataDiode.HealthAPI

  @restart_path "/api/restart"
  @shutdown_path "/api/shutdown"

  setup do
    original = Application.get_env(:data_diode, :health_api_auth_token)
    original_opt_in = Application.get_env(:data_diode, :health_api_allow_unauthenticated_control)

    on_exit(fn ->
      Application.put_env(:data_diode, :health_api_auth_token, original)
      Application.put_env(:data_diode, :health_api_allow_unauthenticated_control, original_opt_in)
    end)

    :ok
  end

  defp call(method, path, headers \\ []) do
    conn = conn(method, path)
    conn = Enum.reduce(headers, conn, fn {k, v}, acc -> put_req_header(acc, k, v) end)
    HealthAPI.call(conn, [])
  end

  # ── R1: control endpoints fail open when no token is configured ──────────
  # The shipped container binds the health API on 0.0.0.0:4000. With no
  # HEALTH_API_AUTH_TOKEN set, POST /api/restart and /api/shutdown are accepted
  # from anyone who can reach the port and run `shutdown -r/-h` as root.
  test "R1: restart is refused when no auth token is configured" do
    Application.put_env(:data_diode, :health_api_auth_token, nil)

    conn = call(:post, @restart_path)

    assert conn.status == 403,
           "unauthenticated /api/restart returned #{conn.status}; an unconfigured token must not mean 'no auth'"
  end

  test "R1: shutdown is refused when no auth token is configured" do
    Application.put_env(:data_diode, :health_api_auth_token, nil)

    conn = call(:post, @shutdown_path)

    assert conn.status == 403,
           "unauthenticated /api/shutdown returned #{conn.status}"
  end

  test "R1: local development can opt in explicitly" do
    Application.put_env(:data_diode, :health_api_auth_token, nil)
    Application.put_env(:data_diode, :health_api_allow_unauthenticated_control, true)

    conn = call(:post, @restart_path)

    assert conn.status == 200
  end

  # ── R2: token comparison must be constant time ───────────────────────────
  test "R2: a token differing in the last byte is refused (no prefix acceptance)" do
    Application.put_env(:data_diode, :health_api_auth_token, "s3cret-token-value")

    conn = call(:post, @restart_path, [{"x-auth-token", "s3cret-token-valuX"}])

    assert conn.status == 403
  end

  test "R2: a token of a different length is refused without raising" do
    Application.put_env(:data_diode, :health_api_auth_token, "s3cret-token-value")

    for candidate <- ["", "s", "s3cret-token-value-longer", String.duplicate("a", 10_000)] do
      conn = call(:post, @restart_path, [{"x-auth-token", candidate}])

      assert conn.status == 403,
             "token #{inspect(String.slice(candidate, 0, 8))}... was not refused"
    end
  end

  test "R2: the correct token is accepted" do
    Application.put_env(:data_diode, :health_api_auth_token, "s3cret-token-value")

    conn = call(:post, @restart_path, [{"x-auth-token", "s3cret-token-value"}])

    assert conn.status == 200
  end

  # ── R3: the health API must not listen on every interface by default ─────
  test "R3: cowboy binds to loopback unless a bind address is configured" do
    Application.delete_env(:data_diode, :health_api_bind)

    opts = HealthAPI.cowboy_options()

    assert opts[:ip] == {127, 0, 0, 1},
           "health API would bind #{inspect(opts[:ip] || :all_interfaces)}; restart/shutdown must not be reachable from the untrusted side"

    assert opts[:port] == 4000
  end

  test "R3: an explicit bind address is honoured" do
    Application.put_env(:data_diode, :health_api_bind, "0.0.0.0")

    on_exit(fn -> Application.delete_env(:data_diode, :health_api_bind) end)

    assert HealthAPI.cowboy_options()[:ip] == {0, 0, 0, 0}
  end

  # ── R4: a missing system command must degrade, not 500 ────────────────────
  # The release image installs iproute2 but not procps, so `uptime` and `top`
  # are absent: every /api/health call raises and the monitoring endpoint that
  # exists precisely for "inaccessible locations" returns 500.
  test "R4: a missing command returns an error instead of raising" do
    assert {:error, _reason} = HealthAPI.safe_cmd("definitely-not-a-real-command-xyz", [])
  end

  test "R4: /api/health returns 200 even when system probes fail" do
    conn = call(:get, "/api/health")

    assert conn.status == 200,
           "health endpoint returned #{conn.status}: a failed probe must not take out monitoring"

    body = Jason.decode!(conn.resp_body)
    assert is_map(body["system"])

    assert body["system"]["load_average"]["one_minute"] in ["unknown", nil] or
             is_binary(body["system"]["load_average"]["one_minute"])
  end

  # ── R5: oversized ingress payloads must be bounded before fabrication ────
  test "R5: a payload larger than a UDP datagram is rejected, not truncated" do
    payload = :binary.copy("A", 70_000)

    assert {:error, :payload_too_large} =
             DataDiode.S1.Encapsulator.build_packet("127.0.0.1", 1234, payload)
  end

  test "R5: a normal payload still fabricates a packet with a valid checksum" do
    assert {:ok, packet} = DataDiode.S1.Encapsulator.build_packet("127.0.0.1", 1234, "hello")
    size = byte_size(packet)
    <<header::binary-size(size - 4), checksum::32>> = packet
    assert :erlang.crc32(header) == checksum
  end

  # ── R6: per-packet INFO logging wears out the SD card ────────────────────
  test "R6: the per-packet success path logs nothing at info level" do
    log =
      capture_log([level: :info], fn ->
        DataDiode.S1.Encapsulator.log_packet_sent(42)
      end)

    assert log == "",
           "per-packet INFO logging will write thousands of lines per second to the SD card: #{log}"
  end

  # ── R7: retries must not sleep inside the GenServer ─────────────────────
  test "R7: a failing send gives up immediately instead of sleeping in the server" do
    failing = fn _packet -> {:error, :eagain} end

    {micros, result} =
      :timer.tc(fn -> DataDiode.S1.Encapsulator.send_packet_with(failing, <<0::64>>) end)

    assert result == {:error, :eagain}

    assert micros < 100_000,
           "send_packet_with slept #{div(micros, 1000)}ms inside the encapsulator; a down S2 stalls all S1 traffic"
  end

  # ── R8: the per-IP rate limiter must bound its own memory ────────────────
  test "R8: tracked IPs are capped so address rotation cannot grow memory without bound" do
    name = :attack_round1_rate_limiter
    start_supervised!({DataDiode.RateLimiter, name: name, max_packets_per_second: 500})

    for i <- 1..12_000 do
      DataDiode.RateLimiter.check_rate_limit("10.0.#{div(i, 256)}.#{rem(i, 256)}", name)
    end

    state = :sys.get_state(name)
    tracked = map_size(state.ip_counts)

    assert tracked <= DataDiode.RateLimiter.max_tracked_ips(),
           "rate limiter tracks #{tracked} source addresses with no cap; spoofed UDP sources exhaust memory"
  end

  # ── R10: no published default credential ─────────────────────────────────
  # runtime.exs used to fall back to a literal token committed to the repo, so
  # every deployment that never set HEALTH_API_TOKEN accepted the same public
  # value on the endpoint that runs `shutdown`.
  test "R10: runtime config ships no default API token" do
    source = File.read!("config/runtime.exs")

    refute source =~ "insecure_change_this_token_in_production",
           "config/runtime.exs still contains the published default token"

    assert source =~ ~s|System.get_env("HEALTH_API_TOKEN")|,
           "HEALTH_API_TOKEN must be read with no default"
  end

  # ── R9: a nil thermal state makes the monitor call itself ────────────────
  test "R9: get_current_state survives a nil thermal state instead of self-calling" do
    pid =
      Process.whereis(DataDiode.EnvironmentalMonitor) ||
        start_supervised!(DataDiode.EnvironmentalMonitor)

    :sys.replace_state(pid, fn state -> %{state | thermal_state: nil} end)

    assert is_map(DataDiode.EnvironmentalMonitor.get_current_state())
  end
end
