defmodule DataDiode.QueryValidator do
  @moduledoc """
  Validates GraphQL and HTTP queries to prevent injection attacks.
  
  Specifically blocks:
  - Null byte injection (V1)
  - Malformed queries
  """
  
  require Logger
  
  @doc """
  Validates a query string for null bytes and other dangerous characters.
  
  Returns {:ok, query} if valid, {:error, reason} if invalid.
  """
  @spec validate(String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def validate(query) when is_binary(query) do
    cond do
      # Reject null bytes
      String.contains?(query, <<0>>) ->
        {:error, "Query contains null bytes"}
      
      # Reject other control characters that could be problematic
      String.match?(query, ~r/[\x00-\x08\x0B-\x0C\x0E-\x1F]/) ->
        {:error, "Query contains control characters"}
      
      true ->
        {:ok, query}
    end
  end
  
  def validate(_query) do
    {:error, "Query must be a string"}
  end
end
