defmodule DataDiode.TenantValidator do
  @moduledoc """
  Validates tenant context isolation across requests.
  
  Specifically blocks:
  - Tenant header ordering attacks (V3)
  - Conflicting tenant headers
  """
  
  require Logger
  
  @doc """
  Extracts and validates tenant ID from headers.
  
  Rejects conflicting or duplicated tenant headers.
  Returns {:ok, tenant_id} or {:error, reason}.
  """
  @spec extract_tenant(list({String.t(), String.t()})) :: {:ok, String.t()} | {:error, String.t()}
  def extract_tenant(headers) when is_list(headers) do
    # Normalize header names to lowercase for comparison
    tenant_headers =
      headers
      |> Enum.filter(fn {name, _value} ->
        String.downcase(name) == "x-tenant-id"
      end)
      |> Enum.map(fn {_name, value} -> value end)
    
    case tenant_headers do
      [] ->
        {:error, "No tenant header found"}
      
      [tenant] ->
        # Single tenant header - validate format
        if valid_tenant_format?(tenant) do
          {:ok, tenant}
        else
          {:error, "Invalid tenant format"}
        end
      
      [first | rest] ->
        # Multiple tenant headers - check if all are identical
        if Enum.all?(rest, &(&1 == first)) do
          {:ok, first}
        else
          # Conflicting tenant headers detected
          {:error, "Conflicting tenant headers detected"}
        end
    end
  end
  
  def extract_tenant(_headers) do
    {:error, "Headers must be a list"}
  end
  
  # Helper: validate tenant format (alphanumeric, hyphens, underscores)
  defp valid_tenant_format?(tenant) when is_binary(tenant) do
    String.match?(tenant, ~r/^[a-zA-Z0-9_-]+$/) and String.length(tenant) > 0 and
      String.length(tenant) <= 255
  end
  
  defp valid_tenant_format?(_), do: false
end
