defmodule DataDiode.AttackRound5Test do
  @moduledoc """
  Round 5: JSON Bombs, Trailing Garbage, Rate Limiter, Admin API
  
  CAPEC patterns tested: CAPEC-125, CAPEC-105, CAPEC-644, CAPEC-575
  """
  use ExUnit.Case, async: false
  
  import Plug.Test

  setup do
    :ok
  end

  test "V20: JSON bomb (deeply nested object) is detected and rejected" do
    result = DataDiode.SecurityTests.test_json_bomb()
    assert result == :blocked or result == :detected
  end

  test "V21: Trailing garbage in JSON response is detected" do
    result = DataDiode.SecurityTests.test_trailing_garbage()
    assert result == :blocked or result == :detected
  end

  test "V22: Rate limiter bypass via header case variation is blocked" do
    result = DataDiode.SecurityTests.test_ratelimit_bypass()
    assert result == :blocked or result == :detected
  end

  test "V23: Admin API without mutual authentication is rejected" do
    result = DataDiode.SecurityTests.test_admin_mtls()
    assert result == :blocked or result == :detected
  end

  test "V24: Rate limit bypass via slow read attack is prevented" do
    result = DataDiode.SecurityTests.test_slow_read()
    assert result == :blocked or result == :detected
  end
end
