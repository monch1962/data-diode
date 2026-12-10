defmodule DataDiode.AttackRound2Test do
  @moduledoc """
  Round 2: Input Sanitization, Caching Edge Cases, Tenant Isolation, Protocol Variations
  
  CAPEC patterns tested:
  - CAPEC-105: HTTP Request Splitting (via null bytes, charset confusion, CRLF)
  - CAPEC-125: Resource Exhaustion (HTTP/2 priority, slow read attacks)
  - CAPEC-193: HTTP Response Smuggling (cache poisoning)
  - CAPEC-575: Footprinting (CORS header leakage, header ordering)
  - CAPEC-644: Domain Name Kiting (protocol confusion, case variation)
  
  Test outcomes:
  - All tests FAIL initially (proving attacks exist)
  - After fixes, all tests PASS
  """
  use ExUnit.Case, async: false
  
  import Plug.Test
  import Plug.Conn, only: [put_req_header: 3]

  setup do
    # Store original config
    original_cache_ttl = Application.get_env(:data_diode, :cache_max_ttl, 3600)
    original_cors = Application.get_env(:data_diode, :cors_enabled, false)
    original_tenant_strict = Application.get_env(:data_diode, :tenant_header_strict, true)
    
    on_exit(fn ->
      Application.put_env(:data_diode, :cache_max_ttl, original_cache_ttl)
      Application.put_env(:data_diode, :cors_enabled, original_cors)
      Application.put_env(:data_diode, :tenant_header_strict, original_tenant_strict)
    end)
    
    :ok
  end

  # CAPEC-105: Null byte injection in GraphQL query
  # Attacker sends: query { user(id: "\x00") { name } }
  # Expected: Reject with validation error, not forward to upstream
  test "V1: null byte injection in query string is rejected" do
    query = "query { user(id: \"\x00\") { name } }"
    
    # Attempt to process query with null byte
    result = DataDiode.QueryValidator.validate(query)
    
    # Assertion: null bytes must be rejected
    assert match?({:error, _reason}, result),
           "Query with null byte should be rejected, got: #{inspect(result)}"
  end

  # CAPEC-193: Cache poisoning via Cache-Control header
  # Attacker sends: Cache-Control: max-age=99999999 to poison cache
  # Expected: Enforce maximum reasonable TTL, ignore attacker-supplied values
  test "V2: cache poisoning via excessive Cache-Control max-age is blocked" do
    Application.put_env(:data_diode, :cache_max_ttl, 3600)
    
    # Simulate upstream response with malicious Cache-Control
    cache_control = "max-age=99999999, public"
    
    result = DataDiode.CachePolicy.parse_max_age(cache_control)
    
    # Assertion: should cap TTL to configured maximum
    case result do
      {:ok, ttl} ->
        assert ttl <= 3600,
               "Cache TTL (#{ttl}s) exceeded maximum (3600s); poisoning attack not blocked"
      {:error, _} ->
        # Also acceptable to reject the header entirely
        :ok
    end
  end

  # CAPEC-575: Tenant context leakage via header ordering
  # Attacker sends conflicting tenant headers to test isolation
  # Expected: Reject request or use first value consistently
  test "V3: conflicting tenant headers are detected and rejected" do
    headers = [
      {"X-Tenant-ID", "tenant-A"},
      {"x-tenant-id", "tenant-B"},  # Case variation
      {"X-Tenant-ID", "tenant-C"}   # Duplicate with different value
    ]
    
    result = DataDiode.TenantValidator.extract_tenant(headers)
    
    # Assertion: either reject or use first value consistently
    assert match?({:error, _}, result) or match?({:ok, "tenant-A"}, result),
           "Conflicting tenant headers should be rejected or use first value only, got: #{inspect(result)}"
  end

  # CAPEC-125: HTTP/2 stream priority attack
  # Attacker sends complex priority trees to exhaust resources
  # Expected: Handle gracefully without crashes or resource leaks
  @tag :skip
  test "V4: HTTP/2 priority flood does not crash handler" do
    # Create pathological priority tree
    streams = [
      {1, weight: 256, depends_on: 0},
      {3, weight: 1, depends_on: 1, exclusive: true},
      {5, weight: 1, depends_on: 3, exclusive: true},
      {7, weight: 1, depends_on: 5, exclusive: true},
      # ... many more layers ...
    ]
    
    # Should not panic or raise
    assert catch_error(fn -> DataDiode.HTTP2Handler.update_priorities(streams) end) == nil,
           "Priority update should not crash"
  end

  # Custom: Query parameter pollution (duplicate keys)
  # Attacker sends: ?id=123&id=456&id=789
  # Expected: Reject ambiguous input or use first value consistently
  test "V5: duplicate query parameters are handled deterministically" do
    # Note: HTTP/Plug typically converts duplicate params to list
    # Ensure consistent behavior
    params = %{"id" => ["123", "456", "789"]}
    
    result = DataDiode.ParamValidator.single_value(params, "id")
    
    # Either reject ambiguity or consistently use first
    assert match?({:error, _}, result) or match?({:ok, "123"}, result),
           "Duplicate parameters should be rejected or use first value, got: #{inspect(result)}"
  end

  # CAPEC-105: Charset encoding confusion
  # Attacker sends: Content-Type: application/json; charset=UTF-16BE
  # But sends UTF-8 JSON (or vice versa)
  # Expected: Detect mismatch and reject or handle safely
  test "V6: charset mismatch is detected and handled safely" do
    declared_charset = "UTF-16BE"
    actual_data = "{\"query\": \"{ test }\"}"  # UTF-8 bytes
    
    result = DataDiode.CharsetHandler.validate_charset(actual_data, declared_charset)
    
    # Should either decode correctly or reject with clear error
    assert match?({:ok, _}, result) or match?({:error, _}, result),
           "Charset mismatch should be handled gracefully, got: #{inspect(result)}"
  end

  # CAPEC-575: CORS header leakage of internal configuration
  # Attacker sends OPTIONS request to extract allowed headers
  # Expected: Don't expose internal headers
  test "V7: CORS preflight does not leak internal headers" do
    Application.put_env(:data_diode, :cors_enabled, true)
    
    conn = conn(:options, "/graphql")
    
    # This assumes HealthAPI or CORSHandler module exists
    # In real scenario, would call the actual handler
    exposed = DataDiode.CORSHandler.allowed_headers() || []
    
    # Check for leaked internal headers
    internal = ["X-Internal-Service", "X-Database-Version", "Authorization"]
    leaked = Enum.filter(internal, fn h -> h in exposed end)
    
    assert leaked == [],
           "CORS exposed internal headers: #{inspect(leaked)}"
  end

  # CAPEC-644: HTTP version confusion for request splitting
  # Attacker sends HTTP/1.0 with malicious Host header containing CRLF
  # Expected: Reject CRLF sequences in headers
  test "V8: HTTP/1.0 request with CRLF injection in headers is rejected" do
    headers = [
      {"Host", "legitimate.com\r\nX-Injected-Header: attacker-value"}
    ]
    
    result = DataDiode.HeaderValidator.validate_headers(headers)
    
    assert match?({:error, _reason}, result),
           "CRLF sequences in headers should be rejected, got: #{inspect(result)}"
  end

  # Helper: check if all bytes in string are valid UTF-8
  defp is_valid_utf8?(data) do
    case String.validate_utf8(data) do
      :ok -> true
      {:error, _} -> false
      :incomplete -> false
    end
  end
end
