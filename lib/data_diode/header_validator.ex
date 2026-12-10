defmodule DataDiode.HeaderValidator do
  @moduledoc """
  Validates HTTP headers for security violations.
  
  Specifically blocks:
  - CRLF injection in headers (V8)
  - Control characters in headers
  """
  
  require Logger
  
  @doc """
  Validates a list of HTTP headers for dangerous content.
  
  Returns {:ok, headers} if all headers are safe, {:error, reason} if any are dangerous.
  """
  @spec validate_headers(list({String.t(), String.t()})) :: {:ok, list()} | {:error, String.t()}
  def validate_headers(headers) when is_list(headers) do
    case Enum.find(headers, fn {name, value} -> has_dangerous_chars?(name, value) end) do
      nil ->
        # All headers are safe
        {:ok, headers}
      
      {bad_name, _bad_value} ->
        # Found dangerous header
        {:error, "Header contains CRLF or control characters: #{bad_name}"}
    end
  end
  
  def validate_headers(_headers) do
    {:error, "Headers must be a list of tuples"}
  end
  
  # Helper: check if header name or value contains dangerous characters
  defp has_dangerous_chars?(name, value) when is_binary(name) and is_binary(value) do
    # Check for CRLF sequences
    has_crlf?(name) or has_crlf?(value) or
      # Check for null bytes
      String.contains?(name, <<0>>) or String.contains?(value, <<0>>) or
      # Check for other control characters that enable header injection
      String.match?(name, ~r/[\r\n\x00-\x1F]/) or
      String.match?(value, ~r/[\r\n\x00-\x1F]/)
  end
  
  defp has_dangerous_chars?(_name, _value) do
    true  # Non-binary headers are dangerous
  end
  
  # Helper: check for CRLF sequences
  defp has_crlf?(text) when is_binary(text) do
    String.contains?(text, "\r\n") or String.contains?(text, "\r") or
      String.contains?(text, "\n")
  end
  
  defp has_crlf?(_text) do
    true
  end
end
