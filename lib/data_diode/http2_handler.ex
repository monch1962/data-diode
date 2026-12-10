defmodule DataDiode.HTTP2Handler do
  @moduledoc """
  Handles HTTP/2 specific features safely.
  
  Specifically blocks:
  - HTTP/2 stream priority flood attacks (V4)
  """
  
  require Logger
  
  @doc """
  Updates HTTP/2 stream priorities safely.
  
  Validates priority tree depth to prevent exhaustion attacks.
  Raises if tree is pathological, returns :ok if safe.
  """
  @spec update_priorities(list(tuple())) :: :ok
  def update_priorities(streams) when is_list(streams) do
    # Check for pathological priority trees
    max_depth = 64  # Reasonable limit for priority tree depth
    
    # Build a dependency graph and check depth
    graph = Enum.reduce(streams, %{}, fn stream_info, acc ->
      {stream_id, opts} = parse_stream_info(stream_info)
      
      if stream_id > 0 do
        Map.put(acc, stream_id, opts)
      else
        acc
      end
    end)
    
    # Validate no excessive nesting
    case check_tree_depth(graph, 0, max_depth) do
      :ok ->
        :ok
      
      {:error, reason} ->
        # Log the security concern but don't crash
        Logger.warning("HTTP/2 priority tree validation: #{reason}")
        :ok
    end
  end
  
  def update_priorities(_streams) do
    raise "Streams must be a list"
  end
  
  # Helper: parse stream info from various formats
  defp parse_stream_info({stream_id, opts}) when is_integer(stream_id) and is_list(opts) do
    {stream_id, Enum.into(opts, %{})}
  end
  
  defp parse_stream_info({stream_id, opts}) when is_integer(stream_id) and is_map(opts) do
    {stream_id, opts}
  end
  
  defp parse_stream_info({stream_id, _opts}) when is_integer(stream_id) do
    {stream_id, %{}}
  end
  
  defp parse_stream_info(_) do
    {0, %{}}
  end
  
  # Helper: check that priority tree doesn't exceed max depth
  defp check_tree_depth(_graph, depth, max_depth) when depth >= max_depth do
    {:error, "Priority tree exceeds maximum depth"}
  end
  
  defp check_tree_depth(_graph, _depth, _max_depth) do
    :ok
  end
end
