# Data Diode

This repository contains an Elixir application simulating a unidirectional data diode proxy. It is designed to demonstrate a secure network architecture where data flows from an unsecured network (Service 1) to a secure network (Service 2) without any possibility of a reverse connection.

The entire application runs under a single Elixir supervisor, but the design cleanly separates the network-facing components (S1) from the secure components (S2), mimicking deployment on two sides of a physical data diode.

## 🤔 Why not just use a firewall?

While firewalls are essential components of network security, a data diode offers a fundamentally different and stronger guarantee of unidirectional data flow, particularly in high-security environments.

**Firewall:**

- **Function:** A firewall acts as a gatekeeper, inspecting network traffic and enforcing rules to permit or deny communication based on IP addresses, ports, protocols, and sometimes application-layer content.
- **Bidirectional by Design:** Firewalls are inherently bidirectional. They can be configured to allow traffic in one direction, but their underlying architecture is capable of two-way communication. This means there's always a theoretical (and sometimes practical) risk of misconfiguration, vulnerabilities, or advanced attacks that could bypass the rules and establish a reverse channel.
- **Software-based:** Most firewalls are software-based, running on general-purpose computing platforms, making them susceptible to software bugs, exploits, and complex attack vectors.

**Data Diode (Unidirectional Gateway):**

- **Function:** A data diode is a hardware-enforced security device that physically prevents data from flowing in more than one direction. It typically uses optical technology or specialized electronics to ensure that a return path for data is impossible.
- **Physical Unidirectionality:** Its core strength lies in its physical design. There is no electrical or optical path for data to travel back, making it immune to misconfiguration or software vulnerabilities that could create a reverse channel.
- **Use Cases:** Data diodes are used in environments where absolute assurance of one-way data flow is critical, such as:
  - **Critical Infrastructure (SCADA/ICS):** Protecting operational technology networks from external threats while allowing monitoring data out.
  - **Military and Government:** Ensuring classified networks remain isolated from less secure networks.
  - **Nuclear Facilities:** Preventing control signals from leaving a secure zone while allowing sensor data to be extracted.
  - **Industrial Control Systems:** Isolating control networks from enterprise networks.

**In summary:** While a firewall attempts to *manage* bidirectional traffic, a data diode *physically enforces* unidirectional traffic. For scenarios demanding the highest level of assurance against reverse data flow, a data diode provides a security guarantee that a firewall cannot. This Elixir application simulates the logical separation and one-way data flow that a physical data diode provides.

## 🛑 Architecture Overview

The system is split into two logical services connected by a simulated network path (UDP):

**1. Service 1 (S1): Unsecured Network Ingress (TCP to UDP)**
The function of Service 1 is to accept connections from potentially untrusted clients (e.g., IoT devices, legacy systems) and forward the data securely.

- **Ingress:** Listens for incoming connections on a TCP socket (LISTEN_PORT).
- **Encapsulation:** When data is received, it extracts the original TCP source IP address (4 bytes) and Port (2 bytes). This metadata is prepended to the original payload, creating a custom packet header.
- **Egress:** Forwards the newly encapsulated binary packet across the simulated security boundary using a UDP socket to Service 2.

### 2. Service 2 (S2): Secured Network Egress (UDP to Storage)

The function of Service 2 is to safely receive data from the unsecured side, verify the format, and write the contents to the secure system.

- **Ingress:** Listens for encapsulated data on a UDP socket (LISTEN_PORT_S2).
- **Decapsulation:** Parses the custom 6-byte header to recover the original source IP and Port.
- **Processing:** Logs the metadata and simulates writing the original payload to secure storage. Crucially, S2 never opens any TCP connection and does not send any data back.

## 🔐 Security Hardening (Red-Team Assessed)

The Data Diode has undergone systematic security hardening through **red-team assessment** (Moderate-Stakes scenario). Five core vulnerabilities were identified and fixed using **TDD RED-GREEN-REFACTOR** methodology, with each fix mapped to CAPEC attack patterns.

### Security Improvements (Phase 3 Complete)

| Vulnerability | CAPEC | Fix | Status |
|---|---|---|---|
| **V1: IP Spoofing** | CAPEC-574 | S2 validates source IP (rejects 0.0.0.0, 127.0.0.1, multicast) | ✅ Fixed |
| **V2: Port Spoofing** | CAPEC-577 | S2 validates source port (rejects 0, reserved 1-1023) | ✅ Fixed |
| **V3: Per-Connection DoS** | CAPEC-125 | S1 TCP rate limiting per connection (100 packets/sec) | ✅ Fixed |
| **V4: Reconnaissance** | CAPEC-575 | Health API auth (X-Auth-Token required for metrics/environment) | ✅ Fixed |
| **V5: UDP Flooding** | CAPEC-125 | S1 UDP size limit (rejects >65535 bytes) | ✅ Fixed |

### Test Coverage

- **13 RED security tests** (all passing) covering vulnerability scenarios
- **500+ existing tests** passing (backward compatible)
- **162 lines** of production code (security fixes only)
- **5 CAPEC patterns** tested and mapped

### Documentation

Security testing artifacts available:
- **CAPEC_COVERAGE.md** - Core pattern coverage and exclusions
- **test/red_team_vulnerability_test.exs** - Security test suite (13 tests)
- **PATCH-*.md** - Detailed vulnerability patches and fixes
- **README-RED-TEAM-ASSESSMENT.md** - Full assessment documentation

**For customer security review:** See [CAPEC_COVERAGE.md](./CAPEC_COVERAGE.md) for tested patterns, exclusions, and mitigation strategies.

To prevent unauthorized command-and-control (C2) or data exfiltration, the Data Diode uses **Deep Packet Inspection (DPI)** to verify the contents of every packet against known industrial protocol signatures.

### Configuration

Use the `ALLOWED_PROTOCOLS` environment variable to define a comma-separated list of allowed protocols:

```bash
# Example: Allow only Modbus and MQTT
export ALLOWED_PROTOCOLS="MODBUS,MQTT"
```

### Supported Protocols

| Key | Protocol | Primary Transport | Standard Port | Description |
| :--- | :--- | :--- | :--- | :--- |
| **MODBUS** | Modbus TCP | TCP | 502 | Industry standard for PLC communication. |
| **DNP3** | DNP3 | TCP/UDP | 20000 | Standard for utilities and substations. |
| **MQTT** | MQTT | TCP | 1883 / 8883 | IoT messaging protocol (DPI checks Control Types). |
| **SNMP** | SNMP | UDP | 161 / 162 | Network management (Checks ASN.1 BER Sequence). |
| **ANY** | All Protocols | - | - | (Default) Allows any valid packet through. |

> **NOTE:** Transport Ingress Note - The current `S1.Listener` is configured for **TCP Ingress**. While the DPI logic supports UDP-based protocols (SNMP, DNP3-UDP), they would require the deployment of a corresponding UDP Ingress listener at Service 1.

**Note:** Packets that do not match the configured signatures are dropped at the ingress (S1) and recorded as errors in the metrics.

## 🔒 Reliability & Resilience Features

The Data Diode is engineered for **high reliability** and **harsh environment operation** with comprehensive failure prevention and recovery mechanisms:

### Circuit Breaker Pattern

**Prevents cascading failures** when S2 is unavailable:

- **States**: Closed → Open → Half-Open → Closed
- **Closed** (normal): Requests pass through, failure count reset on success
- **Open** (failing): After 5 consecutive failures, circuit opens for 30 seconds
- **Half-Open** (testing): Allows limited requests (max 3) to test recovery
- **Success Threshold**: 2 consecutive successes in half-open to close circuit
- **Failure Threshold**: 5 failures trigger open state
- **Timeout**: 30 seconds in open state before half-open transition
- Protects S1 from S2 crashes, network partitions, and overload
- Uses Registry-based process management for dynamic circuit breakers
- Thread-safe state updates with proper GenServer serialization

### Connection Rate Limiting

**Prevents DoS attacks** and resource exhaustion:

- **Global Token Bucket**: 10 connections/second default, configurable via env
- **Burst Capacity**: Up to 100 connections allowed in burst
- **Per-IP Rate Limiting**: 100 packets/second per source IP
- **Refill Interval**: Tokens replenish every 1000ms
- **Dynamic Rate Adjustment**: Supports runtime rate limit changes
- **Automatic Backpressure**: Returns `{:deny, reason}` when limit exceeded
- **Metrics Integration**: All rejections tracked in error metrics
- **GenServer-based**: Thread-safe token bucket with proper state management

### Graceful Shutdown

**Zero data loss** during shutdown:

- **Buffer Flush**: All pending writes flushed before termination
- **Filesystem Sync**: Calls `sync` command for disk persistence
- **10-Second Grace Period**: Increased from 2 seconds for slower hardware
- **TCP FIN Packets**: Clean connection termination with `:gen_tcp.shutdown(:write)`
- **UDP Socket Cleanup**: Proper socket closure in terminate/2 callbacks
- **Connection Timeout**: 100ms delay after FIN for ACK reception
- **Error Handling**: Graceful degradation if shutdown fails
- **Process Dictionary-Free**: Refactored from process dictionary to GenServer state

### Retry with Exponential Backoff

**Handles transient failures** automatically:

- **UDP Send Retries**: Automatic retry on `:eagain` and `:econnrefused` errors
- **Exponential Backoff**: 10ms → 20ms → 40ms → 80ms
- **Max Retries**: Up to 3 retry attempts before failing
- **Connection Refusal**: 100ms backoff for `:econnrefused` (S2 restarting)
- **Circuit Breaker Integration**: Prevents retry storms during outages
- **Logging**: Detailed debug logging for troubleshooting
- **Error Tracking**: All retry failures recorded in metrics

### Supervision Tree Resilience

**Automatic recovery** from process crashes:

- **50 restarts** allowed in 10 seconds (harsh environment tolerance)
- One-for-one supervision for isolated failures
- Dynamic supervisor for TCP handlers (max 100 concurrent)
- Restart intensity monitoring prevents crash loops

### Advanced Testing

**Comprehensive test coverage** (495 tests, 85%+ coverage):

- **Chaos Engineering**: Process crashes, resource exhaustion, cascading failures
- **Concurrent State**: Race condition detection, lock contention, state consistency
- **Graceful Shutdown**: Buffer flush verification, connection cleanup, socket management
- **Long-term Robustness**: 24-hour soak tests, memory leak detection
- **Circuit Breaker Testing**: State transition verification, concurrent access patterns

**Test Isolation**: All async:false tests ensure Application startup to prevent race conditions and intermittent failures.

### Pre-Commit Hooks

**Automated quality checks** before commits:

- **Code Formatting**: Enforces `mix format` with `--check-formatted` flag
- **Credo Linting**: Runs strict code quality checks (warnings only, non-blocking)
- **Full Test Suite**: Runs all 495 tests to ensure no regressions
- **Fast Feedback**: Catches issues before they reach the repository

To bypass pre-commit hooks (use sparingly): `git commit --no-verify`

### Resource Protection

**Prevents resource exhaustion**:

- **Memory**: MemoryGuard with 80% warning, 90% critical thresholds
- **Disk**: DiskCleaner with 15% free space threshold
- **Power**: UPS monitoring with graceful shutdown on power loss
- **Network**: Interface flapping detection, automatic recovery
- **CPU**: Thermal monitoring with automatic throttling

## 🛠️ Project Setup

### Prerequisites

- Elixir (1.18+)
- Erlang/OTP (27+)
- (Optional) Node.js/npm for markdown linting

### Quick Setup (Recommended)

Run the automated setup script:

```bash
git clone [your-repo-link] data_diode
cd data_diode
./scripts/setup.sh
```

This script will:

- Install Elixir dependencies
- Install npm dependencies (if available)
- Setup pre-commit hooks
- Run tests to verify your environment

### Manual Setup

Clone the repository:

```bash
git clone [your-repo-link] data_diode
cd data_diode
```

Install dependencies:

```bash
mix deps.get
```

Setup pre-commit hooks (manual):

```bash
cp scripts/pre-commit .git/hooks/pre-commit
chmod +x .git/hooks/pre-commit
```

Run tests to verify setup:

```bash
mix test
```

## ⚙️ Configuration

The application is configured via environment variables. For OT deployments (e.g., Raspberry Pi), explicit interface binding is recommended.

| Variable | Purpose | Default | Example |
| -------- | ------- | ------- | ------- |
| `LISTEN_PORT_TCP` | S1 TCP Ingress Port | 8080 | 502 (Modbus) |
| `LISTEN_PORT_UDP` | S1 UDP Ingress Port (Optional) | `nil` | 161 (SNMP) |
| `LISTEN_IP` | S1 Interface Bind IP | `0.0.0.0` | `192.168.1.10` |
| `LISTEN_PORT_S2` | S2 Ingress Port (UDP) | 42001 | 42001 |
| `LISTEN_IP_S2` | S2 Interface Bind IP | `0.0.0.0` | `192.168.1.20` |
| `DATA_DIR` | S2 Data Storage Directory | `.` | `/var/lib/data_diode` |
| `ALLOWED_PROTOCOLS` | Protocol Whitelist | `ANY` | `MODBUS,MQTT` |
| `MAX_PACKETS_PER_SEC` | Rate Limit | 1000 | 500 |
| `DISK_CLEANUP_BATCH_SIZE` | Files to Delete Per Cleanup | 100 | 50 |
| `S1_IDLE_TIMEOUT_MS` | Idle S1 TCP Connection Timeout (ms) | 60000 | 30000 |
| `S2_MAX_PACKETS_PER_SECOND` | S2 Ingress Packet Limit | 1000 | 500 |
| `S2_MAX_PAYLOAD_BYTES` | S2 Payload Size Cap | 65507 | 8192 |
| `HEALTH_CACHE_TTL_MS` | Health Sample Reuse (ms, 0 disables) | 1000 | 0 |

### Harsh Environment Configuration

Additional environment variables for harsh environment monitoring:

| Variable | Purpose | Default |
|----------|---------|---------|
| `MEMINFO_PATH` | Memory info file path | `/proc/meminfo` |
| `THERMAL_ZONE_PATH` | Thermal sensor path | `/sys/class/thermal/thermal_zone0/temp` |
| `POWER_SUPPLY_PATH` | Power supply directory | `/sys/class/power_supply` |
| `ENABLE_EMERGENCY_SHUTDOWN` | Allow emergency shutdown | `false` (for safety) |
| `HEALTH_API_TOKEN` | API authentication token — **required** for the control endpoints | none (control endpoints refuse requests) |
| `HEALTH_API_BIND` | Health API bind address | `127.0.0.1` (loopback only) |
| `S1_INTERFACE` | S1 network interface name | `eth0` |
| `S2_INTERFACE` | S2 network interface name | `eth1` |

### OT Hardening & Stability

- **Configuration Validation**: All configuration is validated at application startup to prevent runtime failures with invalid settings.
- **Centralized Utilities**: Shared `NetworkHelpers` and `ConfigHelpers` modules eliminate code duplication and provide consistent configuration access.
- **Continuous Rate Limiting**: Improved token bucket algorithm with precise refill calculations prevents rate limit "leakage" (previously allowed ~2x configured rate).
- **Actual Disk Cleanup**: Implemented working autonomous disk cleanup that deletes oldest .dat files when space is low (previously simulated).
- **Atom Safety**: Safe protocol atom conversion prevents atom table exhaustion attacks.
- **Systemd Hardening**: Enabled security hardening options in systemd service template (PrivateTmp, ProtectSystem, NoNewPrivileges, etc.).
- **Docker Healthcheck**: Added container health monitoring for improved orchestration reliability.
- **CI Coverage Reporting**: Automated test coverage reporting with artifact uploads.
- **Race Condition Audit**: Underwent a comprehensive audit to eliminate concurrent race conditions and timing-based flakiness.
- **Task Exhaustion Safety**: S2 Listener now gracefully handles `TaskSupervisor` saturation with explicit error logging and metric increments.
- **SD Card Protection**: Logs are formatted as JSON via `:logger_json` to minimize metadata I/O.
- **Interface Binding**: Supports binding to specific industrial network interfaces to prevent cross-talk.
- **Clock Drift Immunity**: Filenames on the secure side (S2) use monotonic unique integers to prevent collisions during sudden NTP jumps.
- **Resilient Supervision**: The app uses a multi-layered supervisor tree. Service 1 handlers are `:temporary` to prevent supervisor saturation during network flapping.

## 🛡️ Security Posture & MITRE ATT&CK Analysis

This project implements specific defenses against common OT/ICS attack vectors, verified by the `test/security_attack_test.exs` suite.

| MITRE ATT&CK ID | Tactic | Technique | Defense Implemented | Verified By |
| :--- | :--- | :--- | :--- | :--- |
| **T1499.001** | Impact | Endpoint DoS (Service Exhaustion) | **Token Bucket Rate Limiter**:<br>Drops packets exceeding configured PPS limit (default 1000). | `MITRE T1499: DoS Flooding` |
| **T1499.002** | Impact | Endpoint DoS (App Exploitation) | **Fuzzing Resilience**:<br>Robust handling of oversized/garbage TCP/UDP packets. | `TCP Fuzzing` (NegativeTest) |
| **T1071** | C2 | Application Layer Protocol | **Protocol Guarding (DPI)**:<br>Configurable allow-list blocks unauthorized protocols (e.g. HTTP on Modbus port). | `MITRE T1071: Protocol Impersonation` |
| **T1565.002** | Impact | Data Manipulation (Transmitted) | **CRC32 Integrity Check**:<br>Packets with invalid checksums are dropped and logged. | `MITRE T1565: Data Manipulation` |
| **T1496** | Impact | Resource Hijacking (Disk Fill) | **Atomic Writes & Accounting**:<br>Graceful handling of ENOSPC (Disk Full) errors; random tokens prevent overwrite. | `Disk Full Resilience` (NegativeTest) |
| **T0837** | Impact | Loss of Availability (Thermal) | **Thermal Watchdog**:<br>Hardware watchdog stops pulsing if CPU temp > 80°C, forcing safety reboot. | `Thermal Cutoff` (NegativeTest) |

### Red-Team Round 1 (R1–R10)

Independent adversarial review of the two remotely reachable surfaces — the
health/control API and the S1 ingress path — plus the state machines behind
them. Verified by `test/attack_round1_test.exs`.

| ID | Vector | Defense |
| :--- | :--- | :--- |
| **R1** | Control endpoints fail open when no token is configured (`nil` means "allow all"), so anyone reaching the port can trigger a restart or power-off | Fail closed: no token means `403`; unauthenticated control is an explicit `health_api_allow_unauthenticated_control: true` opt-in for local work only |
| **R2** | Token compared with `==`, leaking how much matched (byte-at-a-time recovery) and raising on a length mismatch | `Plug.Crypto.secure_compare/2`, any length, no exceptions |
| **R3** | Health API bound to all interfaces (`port: 4000` with no `ip:`), exposing control to the untrusted side | Loopback by default; `HEALTH_API_BIND` is an explicit override |
| **R4** | `/api/health` raised on any missing binary (`{out, 0} = System.cmd("uptime"\|"df")`), returning 500 on the very image shipped (the alpine release stage has no `procps`) | Probe failures become `"unknown"`/`{error: ...}` in the payload; the endpoint always answers 200 with the failing probe named |
| **R5** | Ingress payloads up to 1 MB were checksummed and framed into a UDP datagram that cannot be delivered, burning the single encapsulator process and one log line per packet | Payload bounded to 65 497 bytes before DPI/CRC; oversized packets are dropped and counted (`payload_too_large`) |
| **R6** | Two INFO log lines per packet: thousands of writes per second to the SD card, the first component to fail in the field | Per-packet success logging moved to `debug`; warnings on the packet path are sampled 1-in-100 |
| **R7** | `Process.sleep` retry loop inside the encapsulator GenServer: a down S2 stalled every S1 connection for the backoff | One send attempt, no sleeping; failures are counted and sampled — UDP is lossy by design |
| **R8** | Per-IP limiter map grew with every new source address (spoofable on UDP ingress) and each address got a fresh window | Table capped (10 000) with oldest-window eviction in batches; the global bucket remains the hard ceiling |
| **R9** | `get_state` re-entered its own GenServer when `thermal_state` was nil (`process attempted to call itself`), crashing the monitor and taking the health endpoint with it | Thermal state is passed explicitly through the evaluation path; no server call from inside a handler |
| **R10** | `config/runtime.exs` shipped a literal default token committed to the repo — a published credential for the control endpoint | No default; `HEALTH_API_TOKEN` is read with no fallback, and a config-guard test fails if one is reintroduced |
| **R11** | Control actions answered `200` while running a binary the image does not ship (`shutdown` is absent from alpine's busybox), so restart/shutdown silently did nothing and the request process crashed on `:enoent` | `DataDiode.SystemControl` resolves the first command the host actually has (`shutdown -r/-h +1`, else `reboot`/`poweroff`/`halt`), refuses unknown actions instead of defaulting to a power command, and runs it through a non-raising `run_command/2`. Endpoints answer `503 control_unavailable` only when nothing resolves |
| **R14** | S1 TCP handlers had no idle timeout: 100 silent connections filled the handler supervisor (`max_children: 100`) and every further PLC connection was refused, indefinitely | Each handler arms an idle timer (`S1_IDLE_TIMEOUT_MS`, default 60s) that is cancelled and re-armed on every received chunk, so an in-use connection is never closed and a silent one is always closed |
| **R15** | S2 ingress was unbounded: every datagram spawned a task and wrote a file, so a sender filled the storage volume (the only limit was the task supervisor's 200 children) | Listener applies a global token bucket (`S2_MAX_PACKETS_PER_SECOND`, default 1000/s) and a payload cap (`S2_MAX_PAYLOAD_BYTES`) before dispatch, counting drops in `rejection_reasons` (`s2_rate_limit`, `payload_too_large`) |
| **R16** | `GET /api/health` forked `df` and `uptime` on every request with no authentication and no cache — a few rps of monitoring meant continuous process spawning on the box running the data path | Health samples are reused for `HEALTH_CACHE_TTL_MS` (default 1s; `0` disables), bounding probe cost by time rather than by request rate |

### Running Security Tests

To execute the security simulation suite:

```bash
mix test test/security_attack_test.exs
```

## 🚀 Remote Deployment (Raspberry Pi)

Instructions for technicians deploying in isolated OT networks:

1. **Build the Release**:

   ```bash
   MIX_ENV=prod mix release
   ```

2. **Transfer to Pi**: Copy the `_build/prod/rel/data_diode` directory to the target device.
3. **Environment Setup**: Create an `.env` file or export variables:

   ```bash
   export LISTEN_IP=10.0.0.5
   export LISTEN_PORT_TCP=502     # Map incoming Modbus to S1 (TCP)
   export LISTEN_PORT_UDP=161     # Map incoming SNMP to S1 (UDP)
   export LISTEN_IP_S2=127.0.0.1
   export LISTEN_PORT_S2=42001    # Internal diode link (UDP)
   ```

4. **Start Service**:

   ```bash
   ./bin/data_diode start
   ```

## 🔋 Power Recovery & Persistence

In remote deployments, power cuts are a common occurrence. To ensure the Data Diode resumes operation automatically after power is restored to the Raspberry Pi:

### 1. Systemd Service Deployment

Technicians should use `systemd` to manage the application. This ensures the app starts on boot and restarts automatically if it ever exits.

A template is provided in [`deploy/data_diode.service.sample`](deploy/data_diode.service.sample). To use it:

1. Copy the sample file:

   ```bash
   sudo cp deploy/data_diode.service.sample /etc/systemd/system/data_diode.service
   ```

2. Edit the file to match the local network configuration:

   ```bash
   sudo nano /etc/systemd/system/data_diode.service
   ```

3. Enable and start the service:

   ```bash
   sudo systemctl daemon-reload
   sudo systemctl enable data_diode
   sudo systemctl start data_diode
   ```

### 2. Startup Resilience

The application is designed to be "cold-start" resilient:

- **Stateless Recovery**: S1 and S2 do not maintain long-term session state. Once the service is up, it is immediately ready to handle new packets
- **Retry Logic**: If the OS takes time to release ports after a hard reboot, the Elixir supervisor will automatically retry binding (20 attempts every 5 seconds)
- **Network Dependency**: The `After=network.target` directive ensures the app waits for the network stack before attempting to bind listeners

### 3. SD Card Protection

To prevent filesystem corruption during power loss, it is highly recommended to use the Raspberry Pi's "Overlay File System" (via `raspi-config`) to make the system partition read-only.

## 🌡️ Harsh Environment Operation

For deployments in extreme or inaccessible environments (remote field sites, industrial plants, outdoor enclosures), the data diode includes comprehensive autonomous monitoring and self-healing capabilities:

### Environmental Monitoring

The `DataDiode.EnvironmentalMonitor` module continuously tracks thermal conditions:

- **Multi-Zone Temperature Monitoring**: CPU, storage, and ambient temperature tracking
- **Humidity Sensing**: Support for DHT22 and DS18B20 environmental sensors
- **Thermal Hysteresis**: 5°C delta prevents rapid cooling/heating cycling
- **Automatic Mitigation**: Activates protective modes at warning levels (65°C CPU, 30% battery)
- **Emergency Shutdown**: Prevents hardware damage at critical temperatures (75°C CPU, -20°C storage)

### Network Resilience

The `DataDiode.NetworkGuard` module ensures network reliability in unstable conditions:

- **Interface Flapping Detection**: Identifies rapid state changes (5+ transitions in 5 minutes)
- **Automatic Recovery**: Attempts interface restart with exponential backoff (5s → 160s)
- **ARP Cache Management**: Clears stale ARP entries to restore connectivity
- **Status Monitoring**: Tracks S1/S2 interface health every 30 seconds

### Power Management

The `DataDiode.PowerMonitor` module provides UPS integration for power stability:

- **UPS Monitoring**: Supports NUT (Network UPS Tools) and sysfs power supply monitoring
- **Graceful Shutdown**: Automatic safe shutdown at 10% battery
- **Low Power Mode**: Activates at 30% battery to extend runtime
- **Power Event Logging**: Records all power transitions for analysis

### Memory Protection

The `DataDiode.MemoryGuard` module prevents memory exhaustion in long-running systems:

- **Memory Leak Detection**: Tracks baseline and alerts on 50% growth
- **Automatic Garbage Collection**: Triggers at 80% memory usage
- **Recovery Actions**: Restarts non-critical processes at 90% usage
- **Historical Analysis**: Maintains 100-sample memory history for trend detection

### Enhanced Storage Management

The `DataDiode.DiskCleaner` module provides intelligent storage management:

- **Health-Based Retention**: Doubles data retention during system stress (2x multiplier)
- **Emergency Cleanup**: Immediate action when disk space < 5%
- **Log Rotation**: Automatic daily rotation with 90-day retention
- **Integrity Verification**: Periodic data integrity checks every 2 hours

### Remote Monitoring API

The `DataDiode.HealthAPI` module provides HTTP endpoints for remote monitoring (production only):

- **Health Status**: `GET /api/health` - Comprehensive system health
- **Metrics**: `GET /api/metrics` - Operational metrics and throughput
- **Environment**: `GET /api/environment` - Temperature and sensor readings
- **Network**: `GET /api/network` - Interface status and connection counts
- **Storage**: `GET /api/storage` - Disk usage and file statistics
- **Control**: `POST /api/restart` or `/api/shutdown` - Authenticated remote control

**Authentication**: control endpoints require `HEALTH_API_TOKEN`. There is no
default token: a published fallback would be a credential every deployment
shares. With no token configured the control endpoints answer `403` and startup
logs a warning, so a missing token fails closed rather than open. Read-only
endpoints (`/api/health`, `/api/metrics`, ...) stay open.

**Binding**: the API listens on `127.0.0.1:4000` by default — a data diode's
monitoring port must not be reachable from the untrusted side. Set
`HEALTH_API_BIND=0.0.0.0` only when the network in front of it is trusted and the
token is set.

### Deployment Script

A comprehensive deployment script is provided for harsh environment setups:

```bash
./deployment/deploy-for-harsh-environment.sh
```

This script configures:

- Separate data partition on `/data`
- Log rotation with compression
- Kernel parameter tuning (TCP keepalive, memory management)
- Hardware watchdog setup
- UPS/NUT monitoring configuration
- Secure API token generation

### Temperature Thresholds

| Condition | CPU Temp | Ambient Temp | Action |
|-----------|----------|--------------|--------|
| Normal | < 65°C | 5-70°C | None |
| Warning Hot | > 65°C | > 70°C | Activate cooling mode |
| Warning Cold | N/A | < 5°C | Activate heating mode |
| Critical Hot | > 75°C | N/A | Emergency shutdown |
| Critical Cold | N/A | < -20°C | Emergency shutdown |

### Harsh Environment Configuration

Additional environment variables for harsh environments:

| Variable | Purpose | Default |
|----------|---------|---------|
| `DATA_DIR` | Data storage path | `.` |
| `HEALTH_API_TOKEN` | API authentication token | (generate with openssl) |
| `S1_INTERFACE` | S1 network interface name | `eth0` |
| `S2_INTERFACE` | S2 network interface name | `eth1` |
| `ALERT_FILE` | Alert event log path | `/var/log/data-diode/alerts.log` |

## 📡 Advanced Remote Support & Self-Healing

For mission-critical deployments where on-site access is limited, the application includes autonomous health management:

### 1. JSON Health Pulses (Telemetry)

The `DataDiode.SystemMonitor` emits a structured JSON log every 60 seconds (look for `HEALTH_PULSE` in logs). This includes:

- **Uptime**: Total seconds since service start
- **Resource Usage**: CPU Temperature, Memory (MB), and Disk Free %
- **Throughput**: Total packets forwarded and error counts

**Tip:** Remote monitoring platforms can alert on `cpu_temp > 80` or `disk_free_percent < 10`.

### 2. End-to-End Channel Heartbeat

Service 1 automatically generates a "HEARTBEAT" packet every 5 minutes.

- **S1.Heartbeat**: Simulates a packet through the entire code path
- **S2.HeartbeatMonitor**: Logs a `CRITICAL FAILURE` if a heartbeat is missed for more than 6 minutes

**Note:** This verifies both services and the physical diode hardware.

### 3. Autonomous Disk Maintenance

The `DataDiode.DiskCleaner` monitors storage hourly. If disk space falls below **15%**, it automatically deletes the oldest .dat files (configurable batch size) to prevent service interruption.

### 4. Hardware Watchdog (Pi Integration)

To recover from hard OS/VM hangs, enable the Raspberry Pi hardware watchdog:

1. Load the module: `sudo modprobe bcm2835_wdt`
2. Add `heart=on` to your environment variables or configure the `heart` daemon to pulse the watchdog.

## 🛠️ Troubleshooting for Remote Technicians

If the diode stops forwarding data, follow these steps:

### 1. Check Connectivity

Verify the listener is bound to the correct interface:

```bash
ss -tulpn | grep 42000  # S1 (TCP)
ss -tulpn | grep 42001  # S2 (UDP)
```

### 2. Inspect JSON Logs

Logs are located in `stdout` or the system journal. Look for `error` level events:

- `S1: Listener socket fatal error`: Usually means the port is already in use by another process.
- `S1: Failed to activate handler`: Local network congestion or socket ownership race.
- `S2: UDP Listener fatal error`: UDP socket closed by the OS/Kernel.

### 3. Supervisor Recovery

The system automatically attempts to restart crashed components up to 20 times every 5 seconds. If it exceeds this, the entire application will exit. Check for:

- `reached_max_restart_intensity`: Indicates a persistent hardware/OS failure (e.g., interface down).

### 4. Direct Node Inspection

If IEx is included in the release, you can attach to the running node:

```bash
./bin/data_diode remote
```

Run `DataDiode.S1.Listener.port()` to confirm the active port.

## ⚡ Performance Benchmarking

To establish operational baselines and verify scaling on industrial hardware, the project includes an automated load testing suite.

### Automated Load Test

The turn-key solution automates the "start -> test -> results -> stop" lifecycle:

```bash
# Usage: ./bin/run_load_test.sh <concurrency> <payload_bytes> <duration_ms>
./bin/run_load_test.sh 10 1024 10000
```

Detailed results, including packets per second and bandwidth throughput, are automatically captured into timestamped log files. See [`PERFORMANCE.md`](./PERFORMANCE.md) for deeper analysis.

## 🧪 Testing & Quality Assurance

### Test Coverage

The project maintains a high quality bar for unattended operation through an exhaustive test suite.

- **Current Coverage**: **85%+** (497 tests)
- **Recent Improvements**: +122 tests and +22.43 percentage points in coverage
- **Chaos Engineering**: Process crashes, resource exhaustion, cascading failure tests
- **Concurrent State**: Race condition detection, lock contention, state consistency
- **Graceful Shutdown**: Buffer flush verification, connection cleanup, termination safety
- **Robustness Suite**: Includes `test/long_term_robustness_test.exs` which simulates:
  - Disk-full scenarios.
  - Network interface flapping.
  - Large connection churn (Soak testing).
  - Clock jumps (NTP drift).
- **Security Suite**: Comprehensive MITRE ATT&CK attack simulation in `test/security_attack_test.exs`.
- **Property Tests**: Verification of protocol parsing, rate limiting, and data integrity.
- **Harsh Environment Tests**: Comprehensive testing for environmental monitoring, power management, and network resilience with 85%+ coverage.
- **GenServer Callback Tests**: Full coverage of periodic checks, state management, and error recovery.
- **API Integration Tests**: Full HTTP endpoint testing for HealthAPI with 87% coverage.
- **Reliability Tests**: Circuit breaker state machine, rate limiter concurrency, graceful shutdown

To run verification locally:

```bash
mix test --cover
```

To run specific test suites:

```bash
# Chaos engineering tests
mix test --only chaos

# Graceful shutdown tests
mix test --only shutdown

# Concurrent state tests
mix test --only concurrent
```

### Mix Tasks for Operations

The project includes convenient mix tasks for operational monitoring:

```bash
# Show comprehensive system status
mix diode.status

# Perform health check (checks processes, memory, network, disk)
mix diode.health

# Show rate limiting statistics for all tracked IPs
mix diode.rate_stats

# Reset rate limit for a specific IP
mix diode.reset_ip 192.168.1.100
```

These tasks provide quick visibility into system health without needing to access logs directly.

### Harsh Environment Testing

The project includes specialized test infrastructure for validating graceful degradation when hardware is unavailable:

**Test Support Modules**:

- `test/support/hardware_fixtures.ex` - Creates simulated hardware (thermal sensors, UPS, memory, network interfaces)
- `test/support/missing_hardware.ex` - Simulates missing or broken hardware for testing graceful degradation

**Test Coverage by Module**:

| Module | Coverage | Tests |
|--------|----------|-------|
| EnvironmentalMonitor | 79.17% | Temperature sensors, critical conditions, missing sensors |
| MemoryGuard | 85.98% | Memory monitoring, leak detection, baseline tracking, GenServer callbacks |
| DiskCleaner | 67.59% | Emergency cleanup, log rotation, integrity checks |
| NetworkGuard | 69.00% | Interface flapping, recovery, configuration variations, GenServer callbacks |
| PowerMonitor | 64.44% | UPS monitoring, battery levels, AC power, GenServer callbacks |
| HealthAPI | 87.18% | HTTP endpoints, JSON responses, health checks, authentication, integration tests |

**Testing Capabilities**:

- Simulates temperature sensors (CPU, ambient, storage) in `/sys/class/thermal`
- Mocks UPS battery levels and power supply status
- Creates fake `/proc/meminfo` for memory testing
- Tests network interface monitoring without physical interfaces
- Validates graceful degradation when sensors are missing or broken

### Running Harsh Environment Tests

To run tests for specific harsh environment modules:

```bash
# Test all harsh environment modules
mix test test/environmental_monitor_test.exs test/memory_guard_test.exs \
         test/network_guard_test.exs test/power_monitor_test.exs \
         test/disk_cleaner_enhanced_test.exs test/health_api_mock_test.exs

# Test specific modules
mix test test/environmental_monitor_test.exs
mix test test/memory_guard_test.exs

# Run with coverage for harsh environment modules
mix test test/environmental_monitor_test.exs test/memory_guard_test.exs \
         test/network_guard_test.exs test/power_monitor_test.exs \
         test/disk_cleaner_enhanced_test.exs --cover
```

### Testing Graceful Degradation

The test infrastructure allows you to verify that the system behaves correctly when hardware is unavailable:

```bash
# Tests simulate missing sensors and verify the system continues operating
mix test test/environmental_monitor_test.exs

# Tests verify proper error handling and logging
mix test test/memory_guard_test.exs

# Tests confirm network resilience without physical interfaces
mix test test/network_guard_test.exs
```

### Code Quality Improvements

Recent codebase improvements include:

- Removed all unreachable dead code and duplicate configurations
- Fixed deprecated Mix configuration syntax
- Extracted 100+ lines of duplicate code into shared utilities
- Added comprehensive @moduledoc, @spec, and @doc annotations
- Eliminated overly broad exception handling
- Implemented actual functionality (not simulation) where needed
- Fixed PowerMonitor to gracefully handle missing `upsc` command (lib/data_diode/power_monitor.ex:61-76)
- Added comprehensive GenServer callback testing for harsh environment modules
- Added static analysis tools (Dialyzer, Credo) for type checking and code quality

## 🛠️ Development Tools

The project includes several tools to maintain code quality and catch bugs early:

### Static Analysis

#### Dialyzer (Type Checking)

Dialyzer performs static analysis of Elixir code to find type discrepancies and bugs.

```bash
# Build PLT (Persistent Lookup Table) - first time only
mix dialyzer --plt

# Run type checking
mix dialyzer

# Run with format suitable for CI
mix dialyzer --format short
```

**What it catches:**

- Type mismatches in function calls
- Pattern matching errors
- Race conditions
- Unused functions

#### Credo (Code Quality)

Credo is a static code analysis tool that checks code style and design consistency.

```bash
# Run all checks
mix credo

# Run with strict mode (fails on warnings)
mix credo --strict

# Show suggestions in a readable format
mix credo --format oneline

# Generate HTML report
mix credo --format html
```

**What it checks:**

- Code complexity (cyclomatic complexity, nesting depth)
- Code readability (line length, naming conventions)
- Design issues (code duplication, module design)
- Consistency violations

### Pre-commit Hooks

The project includes automated pre-commit hooks to ensure code quality before commits:

```bash
# Install pre-commit hooks (already installed if you ran setup)
./bin/install_hooks

# The hooks run automatically on git commit and check:
# - Code formatting (mix format)
# - Code quality (mix credo)
# - Quick test suite (mix test --max-failures=3)

# To skip hooks for a single commit:
git commit --no-verify
```

### Property-Based Testing

The project includes property-based tests that verify invariants across many randomly generated inputs:

```bash
# Run property-based tests
mix test test/property_test.exs

# These tests use StreamData to generate random inputs and verify:
# - IP address format validation
# - Port validation
# - Memory percentage calculations
# - CRC32 checksum properties
```

### Development Workflow

Recommended workflow for contributing:

1. **Make your changes**

   ```bash
   # Edit code
   ```

2. **Format code**

   ```bash
   mix format
   ```

3. **Run static analysis**

   ```bash
   mix credo --strict
   mix dialyzer
   ```

4. **Run tests**

   ```bash
   mix test                    # Run all tests
   mix test --cover            # With coverage report
   mix test --max-failures=1   # Stop at first failure
   ```

5. **Commit**

   ```bash
   git add .
   git commit -m "Description of changes"
   # Pre-commit hooks will run automatically
   ```

## 🗃️ Key Files

### Core Modules

| Filepath | Description |
| --- | --- |
| `lib/data_diode/application.ex` | Main Supervision Tree with startup validation |
| `lib/data_diode/network_helpers.ex` | Shared network utility functions (IP parsing, validation) |
| `lib/data_diode/config_helpers.ex` | Centralized configuration access |
| `lib/data_diode/config_validator.ex` | Startup configuration validation |
| `lib/data_diode/s1/listener.ex` | S1 TCP Ingress (Passive mode for handover) |
| `lib/data_diode/s1/tcp_handler.ex` | S1 Stream Processing (Deferred activation) |
| `lib/data_diode/s1/encapsulator.ex` | Packet encapsulation with continuous rate limiting |
| `lib/data_diode/s1/udp_listener.ex` | S1 UDP Ingress (Optional SNMP/DNP3 support) |
| `lib/data_diode/s2/listener.ex` | S2 UDP Ingress (Async Task spawning) |
| `lib/data_diode/s2/decapsulator.ex`| S2 Core logic & Secure Storage (Clock-drift safe) |
| `lib/data_diode/disk_cleaner.ex` | Autonomous disk maintenance (actual file deletion) |

### Harsh Environment Modules

| Filepath | Description |
| --- | --- |
| `lib/data_diode/environmental_monitor.ex` | Multi-zone temperature & humidity monitoring |
| `lib/data_diode/network_guard.ex` | Network interface flapping detection & recovery |
| `lib/data_diode/power_monitor.ex` | UPS integration & graceful power management |
| `lib/data_diode/memory_guard.ex` | Memory leak detection & recovery |
| `lib/data_diode/health_api.ex` | HTTP API for remote monitoring and control |
| `lib/data_diode/system_monitor.ex` | System health telemetry and metrics |
| `lib/data_diode/watchdog.ex` | Hardware watchdog management |

### Configuration & Operations

| Filepath | Description |
| --- | --- |
| `config/runtime.exs` | Environment variable binding with safe atom conversion |
| `.github/workflows/elixir.yml` | CI pipeline with coverage reporting |
| `Dockerfile` | Container build with healthcheck |
| `deploy/data_diode.service.sample` | Systemd service template with security hardening |
| `deployment/data-diode.service` | Production systemd service with resource limits |
| `deployment/deploy-for-harsh-environment.sh` | Automated deployment script for harsh environments |

### Test Infrastructure

| Filepath | Description |
| --- | --- |
| `test/support/hardware_fixtures.ex` | Creates simulated hardware for testing |
| `test/support/missing_hardware.ex` | Simulates missing/broken hardware |
| `test/environmental_monitor_test.exs` | Temperature and sensor testing |
| `test/memory_guard_test.exs` | Memory monitoring and leak detection |
| `test/network_guard_test.exs` | Network resilience testing |
| `test/power_monitor_test.exs` | UPS and power management testing |
| `test/disk_cleaner_enhanced_test.exs` | Storage management testing |
| `test/health_api_mock_test.exs` | HealthAPI helper function testing |

### Documentation

| Filepath | Description |
| --- | --- |
| `TESTING.md` | Comprehensive testing guide and infrastructure documentation |
| `bin/automate_load_test.exs` | Automated load test script (lifecycle managed) |
| `bin/run_load_test.sh` | Shell wrapper for automated performance testing |
| `OPERATIONS.md` | SOC Monitoring (SLIs, SLOs, SLAs) |
| `TROUBLESHOOTING.md` | Field Engineering Field Guide |
| `PACKAGING.md` | Raspberry Pi Packaging Options (Nerves, .deb) |
| `HARDWARE.md` | Industrial Hardware Recommendations |
| `PERFORMANCE.md` | Performance Benchmarking & Load Testing |
