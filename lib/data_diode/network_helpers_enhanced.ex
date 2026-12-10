defmodule DataDiode.NetworkHelpers do
  @moduledoc """
  Network utility functions for IP/port validation and binary conversions.
  Enhanced with security validation functions for V1 and V2 fixes.
  """

  @doc """
  Converts a 4-byte binary to an IP address string.
  """
  def binary_to_ip(<<a, b, c, d>>) do
    {:ok, "#{a}.#{b}.#{c}.#{d}"}
  end

  def binary_to_ip(_), do: {:error, :invalid_ip_binary}

  # =========================================================================
  # V1 FIX: IP Address Validation
  # =========================================================================

  @doc """
  Validates that an IP address is a valid unicast source IP.
  
  Rejects:
  - 0.0.0.0 (all zeros)
  - 127.0.0.1 (loopback)
  - 255.255.255.255 (broadcast)
  - 224.0.0.0 - 239.255.255.255 (multicast)
  
  Returns {:ok, ip_string} for valid IPs, {:error, reason} for invalid.
  """
  @spec validate_source_ip!(String.t()) :: {:ok, String.t()} | {:error, atom()}
  def validate_source_ip!(ip_string) when is_binary(ip_string) do
    case :inet.parse_address(String.to_charlist(ip_string)) do
      {:ok, {a, b, c, d}} ->
        validate_ip_tuple({a, b, c, d})

      {:error, :einval} ->
        {:error, :invalid_ip_format}
    end
  end

  defp validate_ip_tuple({0, 0, 0, 0}) do
    {:error, :invalid_source_ip_all_zeros}
  end

  defp validate_ip_tuple({127, 0, 0, 1}) do
    {:error, :invalid_source_ip_loopback}
  end

  defp validate_ip_tuple({255, 255, 255, 255}) do
    {:error, :invalid_source_ip_broadcast}
  end

  defp validate_ip_tuple({a, _b, _c, _d}) when a >= 224 and a <= 239 do
    {:error, :invalid_source_ip_multicast}
  end

  defp validate_ip_tuple({a, b, c, d}) do
    {:ok, "#{a}.#{b}.#{c}.#{d}"}
  end

  # =========================================================================
  # V2 FIX: Port Validation
  # =========================================================================

  @doc """
  Validates that a port number is a valid ephemeral source port.
  
  Rejects:
  - Port 0 (reserved, should not be a source port)
  - Ports 1-1023 (reserved system ports)
  
  Returns {:ok, port} for valid ports, {:error, reason} for invalid.
  """
  @spec validate_source_port!(non_neg_integer()) :: {:ok, non_neg_integer()} | {:error, atom()}
  def validate_source_port!(port) when is_integer(port) do
    cond do
      port == 0 ->
        {:error, :invalid_source_port_zero}

      port >= 1 and port <= 1023 ->
        {:error, :invalid_source_port_reserved}

      port >= 1024 and port <= 65535 ->
        {:ok, port}

      true ->
        {:error, :invalid_source_port_range}
    end
  end

  def validate_source_port!(_), do: {:error, :invalid_port_type}
end
