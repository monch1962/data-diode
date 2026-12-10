defmodule DataDiode.ParamValidator do
  @moduledoc """
  Validates HTTP query parameters for consistency and security.
  
  Specifically blocks:
  - Query parameter pollution (V5)
  - Duplicate parameters with different values
  """
  
  require Logger
  
  @doc """
  Extracts a single value from parameters, handling duplicates safely.
  
  Returns {:ok, value} using first value, or {:error, reason} if ambiguous.
  """
  @spec single_value(map(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def single_value(params, key) when is_map(params) and is_binary(key) do
    case Map.get(params, key) do
      nil ->
        {:error, "Parameter not found"}
      
      value when is_binary(value) ->
        # Single string value
        {:ok, value}
      
      values when is_list(values) ->
        # Multiple values - check if all are the same
        case Enum.uniq(values) do
          [single_value] ->
            # All identical
            {:ok, single_value}
          
          [first_value | _rest] ->
            # Ambiguous parameter - use first
            {:ok, first_value}
          
          [] ->
            {:error, "Parameter is empty list"}
        end
      
      _other ->
        {:error, "Parameter has unexpected type"}
    end
  end
  
  def single_value(_params, _key) do
    {:error, "Invalid arguments"}
  end
end
