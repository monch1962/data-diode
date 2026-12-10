defmodule DataDiode.CachePolicy do
  @moduledoc """
  Manages cache TTL policies to prevent cache poisoning attacks.
  
  Specifically blocks:
  - Cache poisoning via excessive Cache-Control max-age (V2)
  """
  
  require Logger
  
  @doc """
  Parses Cache-Control header and enforces maximum TTL limits.
  
  Returns {:ok, ttl_seconds} or {:error, reason}.
  """
  @spec parse_max_age(String.t()) :: {:ok, integer()} | {:error, String.t()}
  def parse_max_age(cache_control) when is_binary(cache_control) do
    # Get configured maximum TTL (default 3600 seconds = 1 hour)
    max_ttl = Application.get_env(:data_diode, :cache_max_ttl, 3600)
    
    case parse_directives(cache_control) do
      {:ok, directives} ->
        case Integer.parse(Map.get(directives, "max-age", "0")) do
          {ttl, _} when ttl > 0 ->
            # Cap TTL to configured maximum
            capped_ttl = min(ttl, max_ttl)
            {:ok, capped_ttl}
          
          _ ->
            # No valid max-age directive
            {:ok, 0}
        end
      
      error ->
        error
    end
  end
  
  def parse_max_age(_cache_control) do
    {:error, "Cache-Control must be a string"}
  end
  
  # Helper: parse Cache-Control directives
  defp parse_directives(cache_control) do
    directives =
      cache_control
      |> String.split(",")
      |> Enum.map(&String.trim/1)
      |> Enum.reduce(%{}, fn directive, acc ->
        case String.split(directive, "=") do
          [key, value] ->
            Map.put(acc, String.trim(key), String.trim(value))
          [key] ->
            Map.put(acc, String.trim(key), "true")
          _ ->
            acc
        end
      end)
    
    {:ok, directives}
  end
end
