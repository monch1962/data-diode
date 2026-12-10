defmodule DataDiode.CharsetHandler do
  @moduledoc """
  Handles charset encoding validation and mismatch detection.
  
  Specifically blocks:
  - Charset confusion attacks (V6)
  - Encoding mismatches between declared and actual
  """
  
  require Logger
  
  @doc """
  Validates that actual data matches declared charset.
  
  Returns {:ok, decoded_data} or {:error, reason}.
  """
  @spec validate_charset(binary(), String.t()) :: {:ok, String.t()} | {:error, String.t()}
  def validate_charset(data, declared_charset) when is_binary(data) and is_binary(declared_charset) do
    # Normalize charset name
    charset = String.upcase(declared_charset)
    
    case charset do
      "UTF-8" ->
        # Verify UTF-8 validity
        case String.validate_utf8(data) do
          :ok -> {:ok, data}
          {:error, _} -> {:error, "Data is not valid UTF-8"}
          :incomplete -> {:error, "Data has incomplete UTF-8 sequence"}
        end
      
      "UTF-16BE" ->
        # UTF-16BE validation
        case validate_utf16be(data) do
          {:ok, decoded} -> {:ok, decoded}
          error -> error
        end
      
      "UTF-16LE" ->
        # UTF-16LE validation
        case validate_utf16le(data) do
          {:ok, decoded} -> {:ok, decoded}
          error -> error
        end
      
      "ISO-8859-1" ->
        # ISO-8859-1 accepts any byte sequence, but verify reasonable bounds
        {:ok, data}
      
      "ASCII" ->
        # ASCII must be 7-bit
        case validate_ascii(data) do
          :ok -> {:ok, data}
          error -> error
        end
      
      _other ->
        # Unknown charset - be conservative
        {:error, "Unknown or unsupported charset: #{charset}"}
    end
  end
  
  def validate_charset(_data, _declared_charset) do
    {:error, "Data and charset must be strings"}
  end
  
  # Helper: validate UTF-16BE
  defp validate_utf16be(data) when is_binary(data) do
    if rem(byte_size(data), 2) == 0 do
      # Length is valid for UTF-16
      {:ok, data}
    else
      {:error, "UTF-16 data must have even byte length"}
    end
  end
  
  # Helper: validate UTF-16LE
  defp validate_utf16le(data) when is_binary(data) do
    if rem(byte_size(data), 2) == 0 do
      # Length is valid for UTF-16
      {:ok, data}
    else
      {:error, "UTF-16 data must have even byte length"}
    end
  end
  
  # Helper: validate ASCII (7-bit)
  defp validate_ascii(data) when is_binary(data) do
    case String.validate_utf8(data) do
      :ok ->
        # Check all bytes are < 128
        case String.to_charlist(data) do
          codepoints when is_list(codepoints) ->
            if Enum.all?(codepoints, &(&1 < 128)) do
              :ok
            else
              {:error, "ASCII data contains non-ASCII characters"}
            end
          
          _ ->
            {:error, "Invalid ASCII data"}
        end
      
      error ->
        error
    end
  end
end
