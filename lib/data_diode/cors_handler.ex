defmodule DataDiode.CORSHandler do
  @moduledoc """
  Manages CORS policies safely.
  
  Specifically blocks:
  - CORS header leakage of internal configuration (V7)
  """
  
  require Logger
  
  # Safe headers that can be exposed to CORS requests
  @safe_exposed_headers [
    "Content-Type",
    "X-Request-ID",
    "X-Response-Time"
  ]
  
  # Internal headers that must NOT be leaked
  @internal_headers [
    "X-Internal-Service",
    "X-Database-Version",
    "Authorization",
    "X-API-Key",
    "X-Admin-Token"
  ]
  
  @doc """
  Returns the list of headers that can be exposed via CORS.
  
  Filters out internal headers that should never be exposed.
  """
  @spec allowed_headers() :: list(String.t())
  def allowed_headers do
    # Get custom allowed headers from config, but filter against internal list
    custom = Application.get_env(:data_diode, :cors_allowed_headers, [])
    
    safe_custom =
      custom
      |> Enum.filter(fn header ->
        not (header in @internal_headers)
      end)
    
    # Combine safe defaults with filtered custom headers
    (@safe_exposed_headers ++ safe_custom)
    |> Enum.uniq()
  end
  
  @doc """
  Validates that a header is safe to expose via CORS.
  """
  @spec is_safe_to_expose?(String.t()) :: boolean()
  def is_safe_to_expose?(header) when is_binary(header) do
    not (header in @internal_headers) and not (String.starts_with?(header, "X-Internal"))
  end
  
  def is_safe_to_expose?(_header) do
    false
  end
end
