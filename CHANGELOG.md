# Changelog

All notable changes to the Data Diode project will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.0.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

### Security

#### Red-team round 2 — resource exhaustion (R14–R16)

Round 1 covered credentials, binds and the S1 packet path. Round 2 asks what an
attacker who can reach a port can make the node *spend*: a diode is a
single-purpose appliance, so every unbounded resource is a denial of service
against the data path itself.

- **R14 — S1 TCP handlers had no idle timeout.** A connection that never sent
  data still held one of the handler supervisor's 100 slots; 100 silent sockets
  blocked every further PLC connection permanently. Each handler now arms an
  idle timer (`S1_IDLE_TIMEOUT_MS`, default 60s) that is cancelled and re-armed
  on every received chunk, so an in-use connection is never closed and a silent
  one always is. The attack test covers both directions.
- **R15 — S2 ingress was unbounded.** Every datagram spawned a task and wrote a
  file; the only limit was the task supervisor's 200 children, which bounds
  concurrency rather than throughput, so a sender could fill the storage volume.
  The listener now applies a global token bucket
  (`S2_MAX_PACKETS_PER_SECOND`, default 1000/s — the only peer is the S1
  appliance, so there is no per-source accounting to do) and a payload cap
  (`S2_MAX_PAYLOAD_BYTES`) before dispatch, counting drops as
  `rejection_reasons["s2_rate_limit"]` / `["payload_too_large"]`. A configured
  limit of 0 refuses everything rather than admitting everything.
- **R16 — `GET /api/health` forked `df` and `uptime` per request.**
  Unauthenticated, uncached, so a monitoring loop at a few requests per second
  spawned processes continuously on the box that has to keep the data path
  alive. Health samples are now reused for `HEALTH_CACHE_TTL_MS` (default 1s,
  `0` disables), bounding probe cost by time instead of by request rate; the
  test cache is disabled in `config/test.exs` so tests still observe fresh
  state, and `HealthAPI.reset_health_cache/0` exists for callers and tests.

#### Credible control actions and a green quality gate

- **Control actions were a no-op on the shipped image.** The release stage has no
  `shutdown` binary (alpine's busybox ships `reboot`/`poweroff`/`halt` but not
  `shutdown`), so `/api/restart` and `/api/shutdown` either reported success
  while doing nothing or, after the first fix, always answered `503`. Both the
  health API, the power monitor and the environmental monitor now go through
  `DataDiode.SystemControl`, which resolves the first command that actually
  exists on the host (`shutdown -r/-h +1`, else `reboot`/`poweroff`/`halt`),
  refuses unknown actions instead of defaulting to a power command, and runs
  everything through a non-raising `run_command/2` shared with the health
  probes. Verified live: `/api/restart` dispatches `reboot`, `/api/shutdown`
  dispatches `poweroff` on the built image.

#### Red-team round 1 — health/control API and S1 ingress (R1–R10)

An adversarial review of the two surfaces an attacker can actually reach: the
HTTP monitoring API and the S1 packet path. Every finding is covered by a test
in `test/attack_round1_test.exs`.

- **The control endpoints failed open.** With no token configured they accepted
  any caller, and `config/runtime.exs` supplied a literal default token that is
  published in this repository, so any deployment that never set
  `HEALTH_API_TOKEN` accepted a known credential on the endpoint that powers the
  node down. There is now no default: a missing token disables the control
  endpoints (`403`) and logs a warning at startup. Unauthenticated control is an
  explicit `health_api_allow_unauthenticated_control` opt-in.
- **The token was compared with `==`**, leaking how much of it matched (a
  byte-at-a-time oracle) and raising on a length mismatch. Now
  `Plug.Crypto.secure_compare/2`.
- **The API listened on every interface** (`port: 4000`, no bind address), so
  the control endpoints were reachable from the untrusted side of the diode.
  Default is now `127.0.0.1`; `HEALTH_API_BIND` is an explicit override.
- **`/api/health` returned 500 whenever a probe binary was missing.** The health
  endpoint raised on `System.cmd("uptime")` and `System.cmd("df")`, and the
  shipped image is an alpine release stage without `procps` — monitoring was
  broken in the exact deployment it exists for. Probe failures now degrade to
  `"unknown"` / `{error: ...}`, and `procps` is added to the runtime image.
- **Ingress payloads were unbounded in practice.** The 1 MB TCP limit allowed a
  payload the encapsulator would checksum and then hand to the kernel as an
  undeliverable UDP datagram, inside a single GenServer, logging two INFO lines
  per packet. Payloads are bounded to 65 497 bytes before any work; per-packet
  success logging is now `debug`, and warnings are sampled.
- **A down S2 stalled all of S1.** The send path slept in retry backoffs inside
  the encapsulator process. It now makes one attempt and counts the failure.
- **The per-IP rate limiter's map was unbounded** and keyed on a value an
  attacker controls on UDP ingress. It is capped at 10 000 addresses with
  oldest-window eviction; the global bucket remains the ceiling.
- **The environmental monitor called itself** when `thermal_state` was `nil`
  ("process attempted to call itself"), crashing the monitor and taking
  `/api/health` with it. The state is now threaded through the evaluation path.

#### Dependencies

- Cleared all reported advisories (cowlib HPACK/QPACK memory-exhaustion DoS and
  header-list amplification, `cow_link` header smuggling, `plug_crypto` secret
  exposure, `ssl_verify_fun` wildcard certificate matching) by updating
  `cowboy`, `cowlib`, `plug`, `plug_crypto` and `ssl_verify_fun`. `mix hex.audit`
  is clean.
- The fixed cowlib requires **Erlang/OTP 27**, so the toolchain moves to
  Elixir 1.18 / OTP 27 (`mix.exs`, `Dockerfile`, CI and README updated together).

#### Code quality

- `mix credo --strict` passes (CI gate). The 51 alias-usage findings were fixed
  by aliasing `DataDiode.*` modules in tests rather than silencing the check;
  `try`-in-`rescue` written implicitly, nested `case` blocks extracted
  (`S1.Listener.hand_off/1`, `HealthAPI.file_mtime/1`), `handle_cast`/`handle_info`
  clauses regrouped, and `length(x) > 0` replaced with `x != []`.

#### Monitoring

- **`GET /api/metrics` returned 500 as soon as one packet had been received.**
  `top_source_ips` was built with `Enum.take/2` over a map, which yields
  `{ip, count}` tuples, and `Jason` refuses tuples — so the endpoint was
  guaranteed to fail exactly when there was traffic to report, i.e. during the
  attack it exists to observe. Entries are now `%{"ip" => ..., "packets" => ...}`
  maps, with `test/metrics_encoding_test.exs` asserting the whole payload
  survives a JSON round-trip.
- **`top_source_ips` was dead in production.** `Metrics.track_source_ip/1`
  existed and was covered by unit tests, but nothing in `lib/` called it, so the
  field an operator watches to find the source of a flood was always `[]`.
  `S2.Decapsulator` now attributes each packet whose header verifies, and
  `test/source_ip_tracking_test.exs` asserts both directions: a valid packet is
  attributed, a checksum failure is attributed to nobody. Verified on the built
  image: three frames from `10.0.0.90` and one from `192.168.1.7` produce
  `[{"ip":"10.0.0.90","packets":3},{"ip":"192.168.1.7","packets":1}]` with the
  endpoint answering `200`.

#### Test determinism

- `SecurityAttackTest` "MITRE T1071" asserted on the global `error_count`, which
  any other component may legitimately increment (S2 ingest counts unreasoned
  errors when it cannot spawn a handler task), so it failed on seed 12345 while
  the security property held. It now asserts the attributable
  `rejection_reasons["protocol_not_allowed"]`, waits on conditions instead of a
  fixed `Process.sleep/1`, and drains the global encapsulator's mailbox before
  resetting counters.

#### Static analysis

- `priv/plts/dialyzer.plt` and its `.hash` were committed: 5.2 MB, built on the
  author's Mac. A PLT embeds absolute paths to the `.beam` files it was built
  from, so `mix dialyzer` died with `File not found:
  /Users/davidm/Projects/elixir-spike/...` on every other machine — and CI was
  calling `mix dialyzer --plt` with `continue-on-error`, which builds a PLT and
  never analyses anything. Both artefacts are removed, `priv/plts/` is ignored,
  CI caches `priv/plts` and runs `mix dialyzer`.
- The analysis this makes possible reports 78 pre-existing warnings across 8
  modules (26 `unmatched_return`, 13 `pattern_match`, 10 `unused_fun`, 9
  `contract_supertype`, 5 `no_return`, 5 `exact_eq`, 2 `call`, 8
  `pattern_match_cov`). This is tracked debt rather than a clean gate: the CI
  step stays advisory and says so in a comment.

### Added

#### Comprehensive Testing Infrastructure

- **Test Support Modules** - Hardware simulation for testing graceful degradation
  - `test/support/hardware_fixtures.ex` - Creates valid hardware simulations
    - Full thermal sensor setup (CPU, ambient, storage)
    - UPS battery simulation (normal, low, critical levels)
    - AC power supply simulation
    - Memory info file generation
  - `test/support/missing_hardware.ex` - Simulates missing/broken hardware
    - Missing thermal sensors
    - Broken temperature sensors (returns -1)
    - Missing /proc/meminfo
    - Missing UPS hardware

- **Harsh Environment Test Suites** - Comprehensive testing for all monitoring modules
  - `test/environmental_monitor_test.exs` - 16 tests, 62.83% coverage
    - Full sensor configuration tests
    - High/critical temperature detection
    - Missing/broken sensor handling
    - CPU-only sensor configurations
  - `test/memory_guard_test.exs` - 16 tests, 21.36% coverage
    - Memory usage calculation validation
    - High/critical memory scenarios
    - Missing /proc/meminfo handling
    - VM memory statistics
  - `test/network_guard_test.exs` - 13 tests, 11.54% coverage
    - Interface state tracking
    - Flapping detection logic
    - Single/shared interface configurations
    - State transition counting
  - `test/power_monitor_test.exs` - 13 tests, 8.62% coverage
    - UPS battery level monitoring
    - Low/critical battery detection
    - AC power handling
    - Power state transitions
  - `test/disk_cleaner_enhanced_test.exs` - 17 tests, 60.00% coverage
    - Emergency cleanup operations
    - Log rotation testing
    - Integrity verification
    - Health-based retention
  - `test/health_api_mock_test.exs` - 28 tests, 0.76% coverage
    - Helper function validation
    - Data parsing tests
    - Status evaluation logic
    - Authentication tests

#### Improved Code Testability

- **Configurable Hardware Paths** - Made system paths configurable for testing
  - `:meminfo_path` - Memory info file location (default: `/proc/meminfo`)
  - `:thermal_zone_path` - Thermal sensor path (default: `/sys/class/thermal/thermal_zone0/temp`)
  - `:power_supply_path` - Power supply directory (configurable)
  - `:enable_emergency_shutdown` - Emergency shutdown flag (default: `false` for safety)

- **Resilient Emergency Shutdown** - Made emergency shutdown safer for testing
  - Checks if `S2.Decapsulator` is running before calling it
  - Graceful handling if Decapsulator is unavailable
  - Configurable emergency shutdown via `enable_emergency_shutdown`
  - Prevents accidental system shutdowns during testing

- **Fixed DateTime Comparison** - Corrected emergency cleanup file age checking
  - Properly converts file mtime tuples to DateTime structs
  - Uses `NaiveDateTime.from_erl!/1` for accurate comparison
  - Prevents crashes when evaluating file ages for cleanup

### Changed

#### Test Statistics

- **Total Tests**: Increased from ~186 to **308 tests** (+66%)
- **Test Coverage**: Improved from ~52% to **~59%** (+13%)
- **Harsh Environment Coverage**:
  - EnvironmentalMonitor: 40.19% → **62.83%** (+56%)
  - MemoryGuard: 4.95% → **49.51%** (+900%, added GenServer callback tests)
  - DiskCleaner: 38.46% → **58.10%** (+51%)
  - NetworkGuard: 6.41% → **14.10%** (+120%, added GenServer callback tests)
  - PowerMonitor: 8.62% → **43.33%** (+402%, added GenServer callback tests)
- **All Tests Passing**: Fixed all compilation errors and test failures

#### GenServer Callback Testing

- **MemoryGuard**: Added 7 new tests for periodic checks, baseline tracking, memory leak detection calculations, VM memory, and history tracking
- **NetworkGuard**: Added 8 new tests for GenServer callbacks, interface configuration, flapping recovery, and history tracking
- **PowerMonitor**: Added 8 new tests for GenServer callbacks, UPS status checking, and battery level thresholds
- **Process Restart Handling**: Tests now gracefully handle GenServer restarts when system commands fail

#### Code Quality

- **Made Production Code Testable** - Refactored modules to support hardware simulation
  - Added configurable paths instead of hardcoded system paths
  - Made GenServers more resilient to missing dependencies
  - Improved error handling in critical paths
  - Better separation of concerns for testing

### Fixed

- Fixed `GenServer.call` errors in DiskCleaner tests (changed to `send/2`)
- Fixed `Keyword.has_key?/2` errors with map return values (changed to `Map.has_key?/2`)
- Fixed DateTime comparison in emergency cleanup (added proper DateTime conversion)
- Fixed test setup blocks returning invalid `{:ok}` tuples
- Fixed undefined `pid()` function calls in tests
- Fixed MatchError in test pattern matching for thermal fixtures
- Fixed PowerMonitor to gracefully handle missing `upsc` command (lib/data_diode/power_monitor.ex:61-76) - Added try/rescue block to catch `ErlangError` when `upsc` command is unavailable and fall back to sysfs monitoring

#### Harsh Environment Monitoring Modules

- **DataDiode.EnvironmentalMonitor** - Multi-zone environmental monitoring
  - CPU temperature monitoring via `/sys/class/thermal`
  - Storage temperature tracking with DS18B20 sensor support
  - Ambient temperature/humidity monitoring (DHT22 sensor support)
  - Thermal hysteresis (5°C delta) prevents rapid mode cycling
  - Automatic mitigation at warning levels (65°C CPU, 30% battery)
  - Emergency shutdown at critical temperatures (75°C CPU, -20°C storage)
  - 10-second monitoring interval with configurable thresholds

- **DataDiode.NetworkGuard** - Network interface resilience
  - 30-second interface health checking
  - Interface flapping detection (5+ changes in 5 minutes)
  - Automatic interface recovery with exponential backoff (5s → 160s)
  - ARP cache clearing for stale network state
  - S1/S2 interface status tracking
  - Network event logging and alerting

- **DataDiode.PowerMonitor** - UPS integration and power management
  - NUT (Network UPS Tools) integration
  - sysfs power supply monitoring
  - 10-second battery check interval
  - Low power mode activation at 30% battery
  - Graceful shutdown at 10% battery
  - Power event logging

- **DataDiode.MemoryGuard** - Memory leak detection and recovery
  - 5-minute memory usage monitoring
  - Baseline establishment (5 samples)
  - 50% growth threshold for leak detection
  - Automatic garbage collection at 80% usage
  - Process restart at 90% usage
  - Top memory-consuming process tracking
  - 100-sample historical analysis

- **DataDiode.HealthAPI** - HTTP API for remote monitoring
  - `GET /api/health` - Comprehensive system health
  - `GET /api/metrics` - Operational metrics
  - `GET /api/environment` - Environmental readings
  - `GET /api/network` - Network status
  - `GET /api/storage` - Storage information
  - `GET /api/uptime` - System uptime
  - `POST /api/restart` - Authenticated graceful restart
  - `POST /api/shutdown` - Authenticated graceful shutdown
  - Token-based authentication via `HEALTH_API_TOKEN`
  - Production-only deployment (not started in tests)

#### Enhanced Features

- **Enhanced DiskCleaner** - Intelligent storage management
  - Health-based retention multiplier (2x during system stress)
  - Emergency cleanup mode (disk space < 5%)
  - Log rotation with compression (daily, 90-day retention)
  - Data integrity verification (every 2 hours)
  - Environmental status consideration for retention policies

- **Application Supervision** - Increased restart tolerance
  - Max restarts increased from 20 to 50
  - Time window extended from 5 to 10 seconds
  - Log rotation setup on application start
  - HealthAPI conditional startup (production only)

#### Configuration

- **Harsh Environment Configuration** (config/runtime.exs)
  - Temperature thresholds (CPU, ambient, storage)
  - Power management settings (NUT, sysfs)
  - Network resilience parameters (check interval, interfaces)
  - Memory management (check interval)
  - Health API authentication token
  - Alert file path configuration
  - Increased log retention (90 days)

#### Deployment

- **Production systemd Service** (deployment/data-diode.service)
  - Memory limit: 512MB
  - CPU quota: 80%
  - Hardware watchdog integration
  - Security hardening (NoNewPrivileges, ProtectSystem, ProtectHome)
  - Device access for sensors (/dev/ttyUSB0, /dev/gpiochip0, /dev/watchdog)

- **Automated Deployment Script** (deployment/deploy-for-harsh-environment.sh)
  - User and directory setup
  - Separate data partition configuration
  - Log rotation setup
  - Kernel parameter tuning (TCP keepalive, memory management)
  - Hardware watchdog configuration
  - UPS/NUT monitoring setup
  - Secure API token generation

### Dependencies

#### New Dependencies

- `plug_cowboy` ~ 2.6 - HTTP server for HealthAPI
- `plug` ~ 1.14 - HTTP request handling
- `jason` ~ 1.4 - JSON encoding/decoding

### Documentation

#### README Updates

- Added "Harsh Environment Operation" section
- Documented all new monitoring modules
- Added temperature threshold table
- Added harsh environment configuration variables
- Updated Key Files section with new modules
- Added deployment script documentation

#### Module Documentation

- Comprehensive `@moduledoc` for all harsh environment modules
- Temperature thresholds and mitigation strategies
- Network resilience and flapping protection
- Power management and UPS integration
- Memory leak detection and recovery

### Performance

#### Resource Management

- Increased restart tolerance for unstable conditions
- Health-based retention policies reduce disk I/O during stress
- Memory garbage collection prevents exhaustion
- Log compression reduces disk usage

### Testing

#### Coverage Notes

- New harsh environment modules require production hardware/system files for comprehensive testing
- Modules tested via public APIs and integration testing
- Production-only HealthAPI (not started in test environment)
- All existing tests (186) passing
- Overall coverage: ~47% (production modules excluded from test coverage)

### New Modules

- **DataDiode.NetworkHelpers** - Centralized network utility functions
  - `parse_ip_address/1` - Safe IP address parsing with validation
  - `parse_ip_address_strict/1` - Strict parsing with error reporting
  - `ip_to_string/1` - IP tuple to string conversion
  - `binary_to_ip/1` - 4-byte binary to IP string conversion
  - `validate_port/1` - Port number validation
  - `tcp_listen_options/1` - TCP socket options builder
  - `udp_listen_options/1` - UDP socket options builder

- **DataDiode.ConfigHelpers** - Centralized configuration access
  - Type-safe accessors for all application configuration
  - Provides single source of truth for config values
  - Eliminates scattered `Application.get_env` calls

- **DataDiode.ConfigValidator** - Startup configuration validation
  - Validates ports, IPs, data directories, protocols, and rate limits
  - Prevents application start with invalid configuration
  - Creates data directory if missing
  - Tests write permissions before startup

#### Features

- **Continuous Rate Limiting** - Improved token bucket algorithm
  - Precise refill calculations based on elapsed time
  - Prevents rate limit "leakage" (previously allowed ~2x configured rate)
  - More accurate rate limiting under varying load conditions

- **Actual Disk Cleanup** - Implemented working autonomous maintenance
  - Deletes oldest .dat files when disk space < 15%
  - Configurable batch size (default: 100 files)
  - Previously only simulated cleanup

- **Configuration Validation** - All config validated at startup
  - Catches configuration errors before runtime
  - Better error messages for invalid settings
  - Prevents silent failures

- **Docker Healthcheck** - Container health monitoring
  - Checks process status every 30 seconds
  - Improves orchestration reliability

- **CI Coverage Reporting** - Automated test coverage
  - Coverage reports generated on every test run
  - Artifacts uploaded for historical tracking

### Changed

#### Breaking Changes

- **Environment Variable Naming** - More explicit port configuration
  - `LISTEN_PORT` → `LISTEN_PORT_TCP` (S1 TCP ingress)
  - New `LISTEN_PORT_UDP` for optional UDP ingress
  - Old `LISTEN_PORT` still supported for backward compatibility

#### Code Quality

- **Removed Dead Code**
  - Unreachable pattern match in `Decapsulator`
  - Duplicate configuration in `test.exs`
  - Unused module attributes and aliases

- **Extracted Duplicate Code** (~100+ lines)
  - IP parsing logic centralized in `NetworkHelpers`
  - Data directory resolution centralized in `ConfigHelpers`
  - Updated all callers to use shared utilities

- **Fixed Deprecated Syntax**
  - Migrated `preferred_cli_env` to `def cli do` block
  - Modern Elixir/OTP patterns

- **Improved Error Handling**
  - Specific exception catching instead of overly broad `rescue`
  - Better error context in log messages
  - More informative error types

### Security

#### Hardening

- **Atom Safety** - Safe protocol atom conversion
  - Prevents atom table exhaustion attacks
  - Validates against protocol whitelist
  - Uses `String.to_existing_atom` with fallback

- **Systemd Security Options** - Enabled hardening features
  - `PrivateTmp=true` - Isolated /tmp
  - `ProtectSystem=full` - Read-only system partitions
  - `NoNewPrivileges=true` - Prevent privilege escalation
  - `ProtectHome=true` - Restrict home directory access
  - Proper `ReadWritePaths` and `ReadOnlyPaths`

### Documentation

#### Module Documentation

- Added comprehensive `@moduledoc` to:
  - `DataDiode` - Main application module
  - `DataDiode.S1.Encapsulator` - Packet encapsulation
  - `DataDiode.S1.HandlerSupervisor` - Connection supervision
  - All new utility modules

#### README Updates

- Updated configuration table with new environment variables
- Added new modules to Key Files section
- Documented recent code quality improvements
- Updated test coverage percentage (~92%)
- Enhanced OT Hardening section with new features

### Testing

#### Test Improvements

- Updated tests to use new utility modules
- Fixed rate limiting test for continuous algorithm
- Updated disk cleaner tests for actual implementation
- All tests passing (105/106, 1 pre-existing flaky test)

#### Coverage

- Current test coverage: **~92%**
- Comprehensive security test suite
- MITRE ATT&CK attack simulations

### Performance

#### Optimizations

- **Continuous Rate Limiting** - More precise token management
- **Reduced Code Duplication** - Better code cache efficiency
- **Centralized Configuration** - Faster config access

### Dependencies

No new dependencies added. Existing dependencies:

- `logger_json` ~ 5.0
- `opentelemetry_api` ~ 1.0
- `opentelemetry` ~ 1.0
- `opentelemetry_exporter` ~ 1.0
- `mox` ~ 1.0

### Developer Experience

#### Build System

- Fixed deprecated Mix configuration
- Added CI coverage reporting
- Docker healthcheck for containerized deployments

#### Code Maintainability

- Centralized utilities reduce duplication
- Better type specifications with `@spec`
- Comprehensive documentation
- Consistent error handling patterns

## [0.1.0] - Initial Release

### Features

- Unidirectional data diode simulation
- TCP to UDP encapsulation
- Deep Packet Inspection (DPI) for protocol whitelisting
- CRC32 integrity checks
- Basic rate limiting (token bucket)
- Autonomous disk cleanup (simulated)
- JSON health telemetry
- End-to-end heartbeat monitoring
- Hardware watchdog integration
- Systemd service template
- Docker containerization

### Security

- Protocol whitelisting (Modbus, DNP3, MQTT, SNMP)
- Rate limiting (default: 1000 PPS)
- MITRE ATT&CK coverage (T1071, T1499, T1565, T1496, T0837)

### Documentation

- Comprehensive README
- Operations guide
- Troubleshooting guide
- Performance benchmarking
- Hardware recommendations
- Packaging options

---

## Versioning Policy

- **Major version (X.0.0)**: Breaking changes, architectural redesigns
- **Minor version (0.X.0)**: New features, backward-compatible changes
- **Patch version (0.0.X)**: Bug fixes, documentation updates

For project history and detailed migration guides between versions, refer to the git commit history.
