# QUICK START: Red Team Assessment Fixes

## What Happened

Your data-diode repo underwent a **red-team security assessment** (Moderate-Stakes scenario).

**Result:** 5 real vulnerabilities found, all fixable.  
**Status:** RED tests written, GREEN fixes documented and ready to implement.

---

## The 5 Vulnerabilities

| ID | Component | Issue | Risk | Test Count |
|----|-----------|-------|------|-----------|
| V1 | S2 Decapsulator | IP address not validated | 🔴 HIGH | 5 |
| V2 | S2 Decapsulator | Port not validated | 🟠 MED | 3 |
| V3 | S1 TCP Handler | No per-connection rate limit | 🟠 MED | 2 |
| V4 | Health API | GET endpoints leak metrics | 🟠 MED | 3 |
| V5 | S1 UDP Listener | No size limit | 🟠 MED | 3 |

---

## Files You Need to Know

### Documentation
1. **`IMPLEMENTATION-SUMMARY.md`** ← START HERE
   - Complete overview
   - Timeline & next steps
   - Success metrics

2. **`SECURITY_AUDIT_SCENARIO.md`**
   - Why we chose Moderate-Stakes
   - Testing phases
   - Escalation requirements

3. **`../data-diode-red-team-report.md`** (outside repo)
   - Full 20-page assessment
   - Attack scenarios
   - Code examples

### Tests (RED Phase - Failing)
4. **`test/red_team_vulnerability_test.exs`** (NEW)
   - 13 test cases for V1-V5
   - Maps to CAPEC IDs
   - Test scenarios documented

### Fixes (GREEN Phase - Ready)
5. **`PATCH-V1-V2-FIXES.md`**
   - IP + port validation functions
   - Code snippets to apply
   - Testing instructions

6. **`PATCH-V3-V4-V5-FIXES.md`**
   - Per-connection rate limit
   - Health API auth
   - UDP size limit
   - Code snippets for each

7. **`lib/data_diode/network_helpers_enhanced.ex`** (NEW)
   - Ready to merge into `network_helpers.ex`
   - Two validation functions: `validate_source_ip!` and `validate_source_port!`

---

## Implementation Path

### Week 1: Understand & Test (RED Phase)
```bash
cd /path/to/data-diode

# 1. Read the docs
cat IMPLEMENTATION-SUMMARY.md
cat SECURITY_AUDIT_SCENARIO.md

# 2. Run the RED tests (expect failures)
mix test test/red_team_vulnerability_test.exs -v

# Count failures
# Should see: 13 test(s), X failures, X skipped
```

### Week 2: Fix & Verify (GREEN Phase)
```bash
# 1. Apply V1 + V2 fixes
# - Add validate_source_ip! and validate_source_port! to network_helpers.ex
# - Update parse_header in s2/decapsulator.ex
# (See PATCH-V1-V2-FIXES.md for exact code)

# 2. Apply V3 + V4 + V5 fixes
# - Add per-connection rate limit tracking to s1/tcp_handler.ex
# - Add auth to GET endpoints in health_api.ex
# - Add size limit to s1/udp_listener.ex
# (See PATCH-V3-V4-V5-FIXES.md for exact code)

# 3. Test
mix test test/red_team_vulnerability_test.exs -v
# Should see: 13 test(s), 13 passed

mix test  # All 495+ tests should pass
mix credo # Code quality check
mix format --check-formatted
```

### Week 3: Document & Escalate (Phase 5-7)
```bash
# 1. Create CAPEC coverage document
cat > CAPEC_COVERAGE.md << 'EOF'
# CAPEC Coverage for data-diode

## Tested Patterns
- CAPEC-574: Footprinting via IP spoofing (V1)
- CAPEC-577: Footprinting via port reconnaissance (V2)
- CAPEC-125: Flooding/DoS attacks (V3, V5)
- CAPEC-575: Information disclosure (V4)

## Excluded Patterns
- Hardware-based attacks (N/A: software appliance)
- Physical tamper attacks (N/A: software-only)
- Cryptanalysis (N/A: CRC32 is for integrity, not security)

## Coverage Matrix
See test/red_team_vulnerability_test.exs for test code.
EOF

# 2. Update README
# Add: "Security testing completed per Moderate-Stakes scenario"
# Add: Link to CAPEC_COVERAGE.md

# 3. Ready for customer review
```

---

## Quick Commands

```bash
# See what tests are failing
mix test test/red_team_vulnerability_test.exs --only "V1" -v

# Run all 495+ existing tests to ensure no breakage
mix test --exclude chaos_engineering

# Check code quality
mix credo --strict

# Format code
mix format

# Run specific test pattern
mix test test/red_team_vulnerability_test.exs -k "V1 and rejects"
```

---

## Decision: Accept or Modify?

The fixes are **documented but not forced**. You can:

1. **Accept as-is** ✅
   - IP validation rejects: 0.0.0.0, 127.0.0.1, 255.255.255.255, multicast
   - Port validation rejects: 0 and reserved (1-1023)
   - Both are standard security practices

2. **Modify the rules** 🔧
   - Change port range (e.g., allow 1-1024 for testing)
   - Change IP rules (e.g., allow loopback for development)
   - Update tests accordingly

3. **Document exclusion** 📝
   - "We allow X for reason Y"
   - Add to CAPEC_COVERAGE.md
   - Commit to repo for audit trail

---

## Questions?

**Q: Do I need to implement all 5 fixes?**  
A: For customer release (Moderate-Stakes), **yes**. All 5 fix real issues:
- V1 is HIGH (trust boundary) — must fix
- V2-V5 are MEDIUM — should fix before customer ships

**Q: Can I do them one at a time?**  
A: Yes! Each has independent tests. Fix V1, run tests, fix V2, run tests, etc.

**Q: What if a test seems wrong?**  
A: They're part of the RED phase. Tests codify expected behavior. If you disagree:
1. Comment on the test
2. Propose alternative behavior
3. Update test + fix together

**Q: Who wrote these tests?**  
A: Generated by red-team assessment using CAPEC patterns + adversarial thinking. Each test maps to a real attack scenario.

**Q: What's Phase 7 / CAPEC escalation?**  
A: After implementing these 5 fixes, escalate to systematic CAPEC pattern coverage. Run capec-security-hardening skill to test 50+ attack patterns. Document which are tested vs. excluded. Ready for auditor/customer review.

---

## Success Criteria

**RED Phase (Complete ✅)**
- ✅ 13 tests written
- ✅ All failing (expected)
- ✅ Each maps to CAPEC ID

**GREEN Phase (1 week)**
- ⏳ Apply fixes from patch documents
- ⏳ All 13 tests pass
- ⏳ All 495+ tests pass
- ⏳ No code quality issues

**CAPEC Phase (1-2 weeks)**
- ⏳ Run capec-security-hardening skill
- ⏳ Create CAPEC_COVERAGE.md
- ⏳ Customer/auditor review ready

---

**TL;DR:** Read `IMPLEMENTATION-SUMMARY.md`, run the RED tests, apply the patches, run green tests, escalate to CAPEC. ~3 weeks to full security hardening.

