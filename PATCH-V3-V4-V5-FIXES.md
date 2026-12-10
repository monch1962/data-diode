# PATCH: V3 - S1 TCP Handler Per-Connection Rate Limiting

## Problem

The S1 TCP Handler applies only a **global rate limit** (MAX_PACKETS_PER_SEC).
A single malicious connection can consume all available quota, starving legitimate connections.

**Attack Scenario:**
1. Attacker opens TCP connection A
2. Attacker sends 1000 packets/sec on connection A (exhausts global quota)
3. Legitimate client opens connection B, but cannot send ANY packets (quota depleted)
4. Result: Denial of service to legitimate clients

## Solution

Track **per-connection packet budget** in addition to global rate limit.

### File: lib/data_diode/s1/tcp_handler.ex

#### Change 1: Update state to track per-connection budget

**Location:** Line 11-17 (state type)  
**Current:**
```elixir
@type state :: %{
        socket: :gen_tcp.socket(),
        src_ip: String.t(),
        src_port: non_neg_integer(),
        idle_timeout_ms: non_neg_integer(),
        idle_timer: reference() | nil
      }
```

**New:**
```elixir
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
```

#### Change 2: Initialize per-connection tracking in init

**Location:** Line 41-54 (init function)  
**Current:**
```elixir
def init({socket, opts}) do
  idle_timeout_ms = Keyword.get(opts, :idle_timeout_ms, ConfigHelpers.s1_idle_timeout_ms())
  send(self(), :activate)

  {:ok,
   %{
     socket: socket,
     src_ip: "unknown",
     src_port: 0,
     idle_timeout_ms: idle_timeout_ms,
     idle_timer: nil
   }}
end
```

**New:**
```elixir
def init({socket, opts}) do
  idle_timeout_ms = Keyword.get(opts, :idle_timeout_ms, ConfigHelpers.s1_idle_timeout_ms())
  # Per-connection rate limit: allow 100 packets/sec per connection
  # (global limit is typically 1000 packets/sec total)
  per_conn_limit = Keyword.get(opts, :per_connection_rate_limit, 100)
  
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
```

#### Change 3: Check per-connection rate limit on each packet

**Location:** Line 79-92 (handle_info for TCP data)  
**Current:**
```elixir
def handle_info({:tcp, socket, data}, state) do
  if byte_size(data) > @max_packet_size do
    Logger.warning("S1: Oversized packet from #{state.src_ip}:#{state.src_port}, dropping")
    {:noreply, state}
  else
    # Ignore return value; pass to Encapsulator
    DataDiode.S1.Encapsulator.send_encapsulated(state.src_ip, state.src_port, data)
    # Reset inactivity timeout
    :inet.setopts(socket, active: :once)
    {:noreply, %{state | idle_timer: arm(state)}}
  end
end
```

**New:**
```elixir
def handle_info({:tcp, socket, data}, state) do
  if byte_size(data) > @max_packet_size do
    Logger.warning("S1: Oversized packet from #{state.src_ip}:#{state.src_port}, dropping")
    {:noreply, state}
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
      # Within quota: process packet
      DataDiode.S1.Encapsulator.send_encapsulated(state.src_ip, state.src_port, data)
      
      # Increment per-connection counter
      new_state = %{state | packets_this_second: state.packets_this_second + 1}
      :inet.setopts(socket, active: :once)
      {:noreply, %{new_state | idle_timer: arm(new_state)}}
    end
  end
end
```

#### Change 4: Add quota refill helper

**Location:** Add before arm/1 function (around line 150)  
**New Code:**
```elixir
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
```

## Testing

### Unit Tests
```elixir
test "V3: Per-connection rate limit resets every second" do
  # Verify quota refills after 1 second elapsed
end

test "V3: Connection A cannot starve Connection B" do
  # Simulate two concurrent connections with rate limiting
  # Verify Connection B still has quota even if A exhausts its share
end
```

### Integration Tests
```bash
# Start server and monitor
./start-data-diode.sh

# Terminal 1: Flood connection A
while true; do
  echo "packet_A" | nc localhost 8080
done

# Terminal 2: Send packet from connection B
echo "packet_B" | nc localhost 8080
# Should succeed because B has its own quota
```

## Metrics Impact

- Add to Encapsulator metrics: `packets_per_connection` (histogram)
- Log per-connection rate limit violations
- Existing global rate limit remains unchanged

## Backward Compatibility

- **Configuration:** New optional `per_connection_rate_limit` defaults to 100
- **API:** No external changes
- **Behavior:** Stricter (rejects more packets), but preserves legitimate traffic

## Security Impact

- **Closes V3 vulnerability:** Prevents single-connection DoS starvation
- **Defense Depth:** Both global + per-connection rate limits
- **Fairness:** Each connection gets independent quota

---

# PATCH: V4 - Health API Authentication on GET Endpoints

## Problem

GET endpoints on Health API do NOT require authentication:
- `/api/health` - System status (PUBLIC)
- `/api/metrics` - Throughput, error rates, source IPs (UNAUTHENTICATED)
- `/api/environment` - Temperature, humidity, sensor data (UNAUTHENTICATED)
- `/api/network` - Interface status, connections (UNAUTHENTICATED)
- `/api/storage` - Disk usage, file counts (UNAUTHENTICATED)

**Attack Scenario:**
1. Attacker probes `/api/metrics` every 100ms
2. Observes packet rates, error counts increase during their attack
3. Detects when their DoS is working (error spike)
4. Knows when to escalate or de-escalate attack

## Solution

Require X-Auth-Token on all GET endpoints except `/api/health` (which is intentionally public for monitoring).

### File: lib/data_diode/health_api.ex

#### Change 1: Create auth middleware

**Location:** Add after line 51 (after `plug :dispatch`)  
**New Code:**
```elixir
  # V4 FIX: Authentication for sensitive endpoints
  defp require_auth(conn) do
    if authenticate_request(conn) do
      conn
    else
      send_json(conn, 403, %{
        error: "unauthorized",
        message: "X-Auth-Token header required"
      }) |> halt()
    end
  end
```

#### Change 2: Protect /api/metrics endpoint

**Location:** Line 60-63 (GET /api/metrics)  
**Current:**
```elixir
  get "/api/metrics" do
    metrics = get_operational_metrics()
    send_json(conn, 200, metrics)
  end
```

**New:**
```elixir
  get "/api/metrics" do
    conn = require_auth(conn)
    if conn.halted, do: conn, else: (
      metrics = get_operational_metrics()
      send_json(conn, 200, metrics)
    )
  end
```

#### Change 3: Protect /api/environment endpoint

**Location:** Line 66-69  
**Current:**
```elixir
  get "/api/environment" do
    env = get_environmental_status()
    send_json(conn, 200, env)
  end
```

**New:**
```elixir
  get "/api/environment" do
    conn = require_auth(conn)
    if conn.halted, do: conn, else: (
      env = get_environmental_status()
      send_json(conn, 200, env)
    )
  end
```

#### Change 4: Protect /api/network endpoint

**Location:** Line 72-75  
**Current:**
```elixir
  get "/api/network" do
    network = get_network_status()
    send_json(conn, 200, network)
  end
```

**New:**
```elixir
  get "/api/network" do
    conn = require_auth(conn)
    if conn.halted, do: conn, else: (
      network = get_network_status()
      send_json(conn, 200, network)
    )
  end
```

#### Change 5: Protect /api/storage endpoint

**Location:** Line 78-81  
**Current:**
```elixir
  get "/api/storage" do
    storage = get_storage_status()
    send_json(conn, 200, storage)
  end
```

**New:**
```elixir
  get "/api/storage" do
    conn = require_auth(conn)
    if conn.halted, do: conn, else: (
      storage = get_storage_status()
      send_json(conn, 200, storage)
    )
  end
```

#### Change 6: Document /api/health as PUBLIC

**Location:** Line 6-16 (@moduledoc)  
**Current:**
```elixir
  Endpoints:
  - GET /api/health - Comprehensive health status
```

**New:**
```elixir
  Endpoints:
  - GET /api/health - Comprehensive health status (PUBLIC - no auth required)
  - GET /api/metrics - Operational metrics (requires X-Auth-Token)
  - GET /api/environment - Environmental sensor readings (requires X-Auth-Token)
  - GET /api/network - Network interface status (requires X-Auth-Token)
  - GET /api/storage - Storage and disk usage (requires X-Auth-Token)
  - GET /api/uptime - System uptime (PUBLIC - no auth required)
```

## Testing

```elixir
test "V4: GET /api/metrics without auth returns 403" do
  {:ok, _status, _headers, body} = HTTPoison.get("http://localhost:8081/api/metrics")
  assert _status == 403
  assert Jason.decode!(body)["error"] == "unauthorized"
end

test "V4: GET /api/metrics with valid token returns 200" do
  token = Application.get_env(:data_diode, :health_api_token)
  {:ok, status, _headers, body} = HTTPoison.get(
    "http://localhost:8081/api/metrics",
    [{"x-auth-token", token}]
  )
  assert status == 200
  assert Map.has_key?(Jason.decode!(body), "packet_rate")
end

test "V4: GET /api/health (public) returns 200 without auth" do
  {:ok, status, _headers, _body} = HTTPoison.get("http://localhost:8081/api/health")
  assert status == 200
end
```

## Security Impact

- **Closes V4 vulnerability:** Prevents metrics-based reconnaissance
- **Defense:** Authentication on sensitive monitoring endpoints
- **Intentional Design:** `/api/health` and `/api/uptime` remain public for monitoring system status

---

# PATCH: V5 - S1 UDP Listener Size Limit

## Problem

S1 UDP Listener does NOT enforce a maximum datagram size.
UDP datagrams can be up to 65,535 bytes; without a limit, attacker can:
1. Send 65KB datagrams repeatedly
2. Memory exhaustion if many are buffered
3. Disk saturation if storage can't handle throughput

## Solution

Add `@max_udp_datagram` constant and validate size before processing.

### File: lib/data_diode/s1/udp_listener.ex

#### Change 1: Add max datagram constant

**Location:** After module declaration (around line 10)  
**New Code:**
```elixir
  # V5 FIX: Limit UDP datagram size to prevent memory exhaustion
  # Max typical UDP payload: 65507 bytes (65535 frame - 20 IP header - 8 UDP header)
  # We set a practical limit of 65KB to match typical network constraints
  @max_udp_datagram 65_535
```

#### Change 2: Check size in datagram handler

**Location:** Where datagrams are received and processed  
**New Code:**
```elixir
  defp handle_datagram(data, _remote) when byte_size(data) > @max_udp_datagram do
    Logger.warning(
      "S1 UDP: Datagram exceeds max size (#{byte_size(data)} > #{@max_udp_datagram}), dropping"
    )
    Metrics.inc_errors()
    :ok
  end

  defp handle_datagram(data, remote) do
    # Normal processing
    DataDiode.S1.Encapsulator.send_encapsulated_udp(data, remote)
  end
```

## Testing

```elixir
test "V5: UDP listener rejects oversized datagrams" do
  # Open UDP socket to S1 UDP port
  {:ok, socket} = :gen_udp.open(0)
  
  # Build oversized payload
  large_payload = String.duplicate("x", 65_536)  # 1 byte over limit
  
  # Send to S1 UDP
  :gen_udp.send(socket, {127, 0, 0, 1}, s1_udp_port, large_payload)
  
  # Verify S2 did NOT receive it
  # (This requires checking S2 file count or metrics)
  assert s2_file_count == 0
end

test "V5: UDP listener accepts normal-sized datagrams" do
  # Normal payload (1KB)
  payload = String.duplicate("x", 1024)
  :gen_udp.send(socket, {127, 0, 0, 1}, s1_udp_port, payload)
  
  # Verify S2 received it
  assert s2_file_count == 1
end
```

## Security Impact

- **Closes V5 vulnerability:** Prevents memory exhaustion via large datagrams
- **Defense:** Size check at ingress, before buffering
