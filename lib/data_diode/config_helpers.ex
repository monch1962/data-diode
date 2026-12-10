defmodule DataDiode.ConfigHelpers do
  @moduledoc """
  Centralized configuration access helpers for the Data Diode application.
  This module provides a single source of truth for accessing application configuration.
  """

  @doc """
  Returns the configured data directory path.
  Defaults to "." if not configured or set to nil.
  """
  @spec data_dir() :: Path.t()
  def data_dir do
    case Application.fetch_env(:data_diode, :data_dir) do
      {:ok, nil} -> "."
      {:ok, dir} when is_binary(dir) -> dir
      :error -> "."
    end
  end

  @doc """
  Returns the S1 (Service 1) TCP listen port.
  """
  @spec s1_port() :: 0..65_535
  def s1_port do
    Application.get_env(:data_diode, :s1_port, 8080)
  end

  @doc """
  Returns the S1 (Service 1) UDP listen port.
  Returns nil if UDP ingress is disabled.
  """
  @spec s1_udp_port() :: 0..65_535 | nil
  def s1_udp_port do
    Application.get_env(:data_diode, :s1_udp_port, nil)
  end

  @doc """
  Returns the S1 (Service 1) bind IP address.
  """
  @spec s1_ip() :: binary() | nil
  def s1_ip do
    Application.get_env(:data_diode, :s1_ip, nil)
  end

  @doc """
  Returns the S2 (Service 2) UDP listen port.
  """
  @spec s2_port() :: 0..65_535
  def s2_port do
    Application.get_env(:data_diode, :s2_port, 42_001)
  end

  @doc """
  Returns the S2 (Service 2) bind IP address.
  """
  @spec s2_ip() :: binary()
  def s2_ip do
    Application.get_env(:data_diode, :s2_ip, "0.0.0.0")
  end

  @doc """
  Returns the maximum packets per second rate limit.
  """
  @spec max_packets_per_second() :: pos_integer()
  def max_packets_per_second do
    Application.get_env(:data_diode, :max_packets_per_sec, 1000)
  end

  @doc """
  Returns the allowed protocols whitelist.
  """
  @spec allowed_protocols() :: [atom()]
  def allowed_protocols do
    Application.get_env(:data_diode, :allowed_protocols, [:any])
  end

  @doc """
  Returns the disk cleaner interval in milliseconds.
  """
  @spec disk_cleaner_interval() :: pos_integer()
  def disk_cleaner_interval do
    Application.get_env(:data_diode, :disk_cleaner_interval, 3_600_000)
  end

  @doc """
  Returns the disk cleanup batch size (number of files to delete at once).
  """
  @spec disk_cleanup_batch_size() :: pos_integer()
  def disk_cleanup_batch_size do
    Application.get_env(:data_diode, :disk_cleanup_batch_size, 100)
  end

  @doc """
  Idle timeout for an S1 TCP connection, in milliseconds.

  A client that opens a connection and never sends data holds a handler slot
  (the DynamicSupervisor caps them at 100); without a timeout a few silent
  sockets take the diode's ingress offline for good.
  """
  @spec s1_idle_timeout_ms() :: pos_integer()
  def s1_idle_timeout_ms do
    Application.get_env(:data_diode, :s1_idle_timeout_ms, 60_000)
  end

  @doc """
  Maximum S2 ingress packets per second, refilled as a token bucket.

  S2 has no per-peer accounting (the peer is the S1 appliance), so this is a
  single global bucket: it bounds how much work — a task spawn and a file write —
  a sender can buy per second.
  """
  @spec s2_max_packets_per_second() :: non_neg_integer()
  def s2_max_packets_per_second do
    Application.get_env(:data_diode, :s2_max_packets_per_second, 1_000)
  end

  @doc """
  Maximum S2 payload in bytes, applied before the packet is dispatched.
  """
  @spec s2_max_payload_bytes() :: pos_integer()
  def s2_max_payload_bytes do
    Application.get_env(:data_diode, :s2_max_payload_bytes, 65_507)
  end

  @doc """
  How long a `/api/health` sample is reused, in milliseconds.

  The endpoint forks `df` and `uptime` per request and is unauthenticated; a
  monitoring loop at a few requests per second would spawn processes
  continuously. `0` disables the cache (tests do this so they observe fresh
  state).
  """
  @spec health_cache_ttl_ms() :: non_neg_integer()
  def health_cache_ttl_ms do
    Application.get_env(:data_diode, :health_cache_ttl_ms, 1_000)
  end
end
