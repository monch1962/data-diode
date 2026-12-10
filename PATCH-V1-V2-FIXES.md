# PATCH: S2 Decapsulator - Add IP and Port Validation (V1 + V2 Fixes)

This patch adds validation for source IP addresses (V1) and port numbers (V2) 
in the S2 decapsulator, preventing spoofed/invalid packets from reaching storage.

## Changes

### File: lib/data_diode/s2/decapsulator.ex

#### Change 1: Update parse_header to validate IP and port

**Location:** Line 102-117  
**Current Code:**
```elixir
  def parse_header(packet) when byte_size(packet) >= 10 do
    size = byte_size(packet)
    payload_size = size - 6 - 4
    <<header_payload::binary-size(payload_size + 6), checksum::integer-unsigned-big-32>> = packet

    if :erlang.crc32(header_payload) == checksum do
      <<ip_binary::binary-4, port::integer-unsigned-big-16, payload::binary>> = header_payload
      {:ok, ip_string} = NetworkHelpers.binary_to_ip(ip_binary)
      {:ok, ip_string, port, payload}
    else
      {:error, :integrity_check_failed}
    end
  end
```

**New Code (with V1 + V2 fixes):**
```elixir
  def parse_header(packet) when byte_size(packet) >= 10 do
    size = byte_size(packet)
    payload_size = size - 6 - 4
    <<header_payload::binary-size(payload_size + 6), checksum::integer-unsigned-big-32>> = packet

    if :erlang.crc32(header_payload) == checksum do
      <<ip_binary::binary-4, port::integer-unsigned-big-16, payload::binary>> = header_payload
      
      # V1 FIX: Validate source IP (reject 0.0.0.0, 127.0.0.1, 255.255.255.255, multicast)
      with {:ok, ip_string} <- NetworkHelpers.binary_to_ip(ip_binary),
           {:ok, _validated_ip} <- NetworkHelpers.validate_source_ip!(ip_string),
           {:ok, _validated_port} <- NetworkHelpers.validate_source_port!(port) do
        {:ok, ip_string, port, payload}
      else
        {:error, reason} -> {:error, reason}
      end
    else
      {:error, :integrity_check_failed}
    end
  end
```

**Rationale:**
- Uses `with` pattern matching to chain validation steps
- Each validation returns `{:ok, value}` or `{:error, reason}`
- If any validation fails, the error bubbles up and packet is rejected
- Maintains existing error handling in `process_packet`

## Implementation Steps

1. Update `lib/data_diode/network_helpers.ex` to add:
   - `validate_source_ip!(ip_string)` function
   - `validate_source_port!(port)` function

2. Update `lib/data_diode/s2/decapsulator.ex`:
   - Modify `parse_header/1` to call validation functions
   - Update error logging to report validation failures

3. Run tests:
   ```bash
   mix test test/red_team_vulnerability_test.exs --only "V1" -v
   mix test test/red_team_vulnerability_test.exs --only "V2" -v
   ```

4. Verify all 495 tests still pass:
   ```bash
   mix test
   ```

## Validation Behavior

### V1: IP Validation
- **0.0.0.0** → `:invalid_source_ip_all_zeros` (logged as ERROR)
- **127.0.0.1** → `:invalid_source_ip_loopback` (logged as ERROR)
- **255.255.255.255** → `:invalid_source_ip_broadcast` (logged as ERROR)
- **224.0.0.1 (multicast)** → `:invalid_source_ip_multicast` (logged as ERROR)
- **Valid IP (e.g., 192.168.1.100)** → Accepted, logged as INFO

### V2: Port Validation
- **Port 0** → `:invalid_source_port_zero` (logged as ERROR)
- **Port 22 (reserved)** → `:invalid_source_port_reserved` (logged as ERROR)
- **Port 49152 (ephemeral)** → Accepted, logged as INFO

## Impact on Metrics and Logging

- Invalid packets are counted in `Metrics.inc_errors()`
- Error reason is logged: "S2: Failed to parse header: :invalid_source_ip_all_zeros"
- Packet is NOT written to secure storage
- Source IP is NOT tracked in `Metrics.track_source_ip()` (happens after validation now)

## Backward Compatibility

- **Configuration:** No changes required
- **API:** `process_packet/1` behavior unchanged (still returns `:ok` or `{:error, reason}`)
- **Storage:** No files written for rejected packets (improvement)
- **Tests:** 5 new RED tests added; existing 495 tests should still pass

## Security Impact

- **Closes V1 vulnerability:** Prevents IP spoofing (0.0.0.0, 127.0.0.1, multicast)
- **Closes V2 vulnerability:** Prevents port spoofing (0, reserved ports)
- **Defense:** Reject at boundary, before any state changes
- **Audit trail:** Invalid packets logged with reason code
