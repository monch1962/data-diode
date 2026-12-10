defmodule DataDiode.S2.Decapsulator do
  @moduledoc """
  Decapsulates UDP packets from Service 1 and writes to secure storage.

  Extracts original TCP payload with source IP/port metadata.
  Implements integrity checking via CRC32 checksums.
  """

  require Logger

  # OpenTelemetry Tracing
  import OpenTelemetry.Tracer

  alias DataDiode.ConfigHelpers
  alias DataDiode.Metrics
  alias DataDiode.NetworkHelpers
  alias DataDiode.S2.HeartbeatMonitor

  # --------------------------------------------------------------------------
  # API Functions
  # --------------------------------------------------------------------------

  @doc """
  Flushes any pending writes and ensures data is synced to disk.
  Called during graceful shutdown to prevent data loss.
  """
  @spec flush_buffers() :: :ok
  def flush_buffers do
    Logger.info("S2 Decapsulator: Flushing buffers and syncing filesystem")

    # Sync filesystem to ensure all writes are persisted
    case System.cmd("sync", [], stderr_to_stdout: true) do
      {_, 0} ->
        Logger.info("S2 Decapsulator: Filesystem sync completed")
        :ok

      {output, _} ->
        Logger.warning("S2 Decapsulator: Filesystem sync had issues: #{output}")
        :ok
    end
  end

  @doc "Decapsulates a UDP packet to extract the original TCP payload and metadata."
  @callback process_packet(binary()) :: :ok | {:error, term()}
  @spec process_packet(binary()) :: :ok | {:error, term()}
  def process_packet(packet) do
    # Start a nested span for parsing the raw packet header
    with_span "diode_s2_parse_header", [] do
      case parse_header(packet) do
        {:ok, src_ip, src_port, payload} ->
          handle_decapsulated_packet(src_ip, src_port, payload)

        {:error, reason} ->
          Metrics.inc_errors()
          # Record exception in the span
          record_exception(%RuntimeError{message: to_string(reason)})
          Logger.error("S2: Failed to parse header: #{reason}")
          {:error, reason}
      end
    end
  end

  defp handle_decapsulated_packet(src_ip, src_port, payload) do
    set_attributes(%{
      "diode.source_ip" => src_ip,
      "diode.source_port" => src_port
    })

    # Attribute the packet to its source. Without this, `top_source_ips` in
    # GET /api/metrics stays empty for the lifetime of the process, so an
    # operator looking for the source of a flood sees nothing.
    Metrics.track_source_ip(src_ip)

    Logger.info(
      "S2: Decapsulated packet from #{src_ip}:#{src_port}. Payload size: #{byte_size(payload)} bytes."
    )

    process_packet_payload(src_ip, src_port, payload)
  end

  defp process_packet_payload(_src_ip, _src_port, "HEARTBEAT") do
    HeartbeatMonitor.heartbeat_received()
    :ok
  end

  defp process_packet_payload(src_ip, src_port, payload) do
    case write_to_secure_storage(src_ip, src_port, payload) do
      :ok ->
        :ok

      {:error, reason} ->
        Metrics.inc_errors()
        {:error, reason}
    end
  end

  # --------------------------------------------------------------------------
  # Internal Parsing Logic
  # --------------------------------------------------------------------------

  # Parses the 10-byte+ packet (4-byte IP, 2-byte port, payload, 4-byte CRC).
  def parse_header(packet) when byte_size(packet) >= 10 do
    # Format: <<IP(4), Port(2), Payload(N), Checksum(4)>>
    size = byte_size(packet)
    payload_size = size - 6 - 4
    <<header_payload::binary-size(payload_size + 6), checksum::integer-unsigned-big-32>> = packet

    # Verify integrity
    if :erlang.crc32(header_payload) == checksum do
      <<ip_binary::binary-4, port::integer-unsigned-big-16, payload::binary>> = header_payload
      
      # V1+V2 FIX: Validate source IP and port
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

  # Fallback for packets that are too short to contain the header + checksum.
  def parse_header(_packet) do
    {:error, :invalid_packet_size_or_missing_checksum}
  end

  # --------------------------------------------------------------------------
  # Secure Storage Logic (Hardened)
  # --------------------------------------------------------------------------

  # Helper to simulate writing the data out to the secure environment using an atomic pattern.
  defp write_to_secure_storage(_src_ip, src_port, payload) do
    # Create a nested span to measure the latency of the "secure write" step
    with_span "diode_s2_secure_write", [] do
      file_name = generate_filename(src_port)
      temp_name = file_name <> ".tmp"

      # Add relevant attributes to the span
      set_attributes(%{
        "diode.write.filename" => file_name,
        "diode.write.bytes" => byte_size(payload)
      })

      # Hardening: Atomic Write Pattern (Write to .tmp then Rename)
      case File.write(temp_name, payload) do
        :ok ->
          case File.rename(temp_name, file_name) do
            :ok ->
              Logger.debug("S2: Atomic write successful: #{file_name}")
              :ok

            {:error, reason} ->
              Logger.error("S2: Atomic rename failed for #{file_name}: #{inspect(reason)}")
              # Cleanup partial file if possible
              File.rm(temp_name)
              {:error, reason}
          end

        {:error, reason} ->
          Logger.error("S2: Secure write failed for #{temp_name}: #{inspect(reason)}")
          {:error, reason}
      end
    end
  end

  defp generate_filename(port) do
    # OT Hardening: Add unique integer AND randomness to ensure no collisions
    # even if clock jumps back (e.g. reboot to 1970) and unique_integer resets.
    unique = System.unique_integer([:positive, :monotonic])
    random_token = :crypto.strong_rand_bytes(4) |> Base.encode16()

    Path.join(
      ConfigHelpers.data_dir(),
      "data_#{:os.system_time(:millisecond)}_#{unique}_#{random_token}_#{port}.dat"
    )
  end
end
