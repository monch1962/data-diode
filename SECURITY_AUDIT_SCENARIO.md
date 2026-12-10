# SECURITY_AUDIT_SCENARIO.md

**Project:** data-diode (Unidirectional network data flow appliance)  
**Date:** December 10, 2026  
**Scenario Selected:** Moderate-Stakes  

---

## Scenario Rationale

**Who uses this code?** Customers deploying as network security appliance  
**What data does it touch?** Network traffic from unsecured network (S1) to secured network (S2)  
**Blast radius if compromised?** Critical: reverse data flow possible, security guarantee broken  
**Will auditors/acquirers ask for security proof?** Yes, definitely  

**Conclusion:** Moderate-Stakes (customer-facing, possible acquisition, security audit expected)

---

## Security Testing Plan

### Phase 0–1: Project Analysis & Attack Surface
- ✅ **Complete.** See red-team report.

### Phases 2–7: Iterative Red-Team Testing (Project-Specific)

**Methodology:** Adversarial thinking, TDD RED-GREEN-REFACTOR

**Current Round 1 Findings:** 5 real vulnerabilities identified
1. **V1 (HIGH):** S2 IP address not validated → allows spoofed IPs (0.0.0.0, 127.0.0.1)
2. **V2 (MEDIUM):** S2 port not range-validated → allows reserved/zero ports
3. **V3 (MEDIUM):** S1 TCP no per-connection rate limit → DoS via connection starvation
4. **V4 (MEDIUM):** Health API GET endpoints leak metrics without auth → reconnaissance
5. **V5 (MEDIUM):** S1 UDP no size limit → memory/disk exhaustion if UDP enabled

**Stopping Criteria for Moderate-Stakes:**
- Run Phases 2–7 iteratively (Red-team rounds)
- Each round: find issues, write tests, implement fixes
- Stop when escalation gate is reached (Phase 7)
- **MUST escalate** to capec-security-hardening skill for CAPEC coverage
- Create CAPEC_COVERAGE.md documenting tested + excluded CAPEC patterns

---

## Escalation Gate (Phase 7)

**Current Status:** Reached after Round 1 (5 vulnerabilities + fixes identified)

**Escalation Path:** Moderate-Stakes REQUIRES

```
[ Round 1 Findings ] (5 vulnerabilities)
        ↓
[ Phase 7 Escalation Gate ]
        ↓
[ Delegate to capec-security-hardening skill ]
        ↓
[ Systematic CAPEC Coverage: Core Patterns Only ]
        ↓
[ Document: CAPEC_COVERAGE.md ]
        ↓
[ Coverage Proof Ready for Customer/Auditor Review ]
```

---

## Coverage Proof Requirements (Moderate-Stakes)

**Goal:** Demonstrate that core CAPEC patterns relevant to data-diode are tested.

**Core Pattern Categories (Initial Assessment):**
- CAPEC-574: Footprinting via IP spoofing
- CAPEC-577: Footprinting via port reconnaissance
- CAPEC-125: Flooding/DoS attacks
- CAPEC-575: Information disclosure/metrics leakage
- CAPEC-644: UDP Flood attacks
- CAPEC-630: Deserialization attacks (N/A: no deserialization)
- CAPEC-621: Weak cryptography (N/A: uses CRC32 for integrity, OK)

**Exclusions (documented in CAPEC_COVERAGE.md):**
- Hardware-based attacks (N/A: software appliance)
- Physical tamper attacks (N/A: software-only)
- Cryptanalysis/SHA1 attacks (N/A: CRC32 is for integrity, not security)

**Testing Approach:**
- Phase 2 (RED): Write 5 failing tests for V1–V5 (tied to CAPEC IDs)
- Phase 3 (GREEN): Implement fixes
- Phase 4: Validate all tests pass
- Phase 5: Document in README + CAPEC_COVERAGE.md
- Phase 7: Escalate to capec-security-hardening for remaining patterns

---

## Success Criteria

✅ **Moderate-Stakes Scenario Success Requires:**

1. **Phase 7 Escalation:** Completed (this document + red-team report)
2. **CAPEC Escalation:** Delegate to `capec-security-hardening` skill
3. **Core Patterns Tested:** At least 5–10 core CAPEC patterns with Red/Green tests
4. **Exclusions Documented:** CAPEC_COVERAGE.md lists patterns NOT tested + why
5. **Proof of Coverage:** Customer/auditor can verify test coverage against CAPEC IDs
6. **Ready for Audit:** Security testing documented, reproducible, defensible

---

## Timeline

- **Phase 2 (RED):** Week 1 — Write 5 failing tests (V1–V5)
- **Phase 3 (GREEN):** Week 1–2 — Implement fixes, verify tests pass
- **Phase 4–5 (Validation):** Week 2 — Document in README, CAPEC_COVERAGE.md
- **Phase 7 (Escalation):** Week 2–3 — Run capec-security-hardening for core patterns
- **Ready for Release:** Week 3

---

## Next Step

**Run Phase 2 (RED):** Execute the red-team skill to generate failing tests for V1–V5.

```bash
# Invoke with scenario selection
hermes-agent --skill red-team-security-hardening \
  --scenario moderate-stakes \
  --phase 2 \
  --repo /path/to/data-diode
```

**Expected Output:**
- 5 new test files in `test/security_attack_test/`
- Failing tests for IP validation, port validation, rate limiting, auth, UDP limits
- CAPEC ID mapping (CAPEC-574, CAPEC-577, CAPEC-125, CAPEC-575, CAPEC-644)

---

**Scenario:** Moderate-Stakes  
**Testing Discipline:** TDD RED-GREEN-REFACTOR  
**Coverage Proof:** CAPEC_COVERAGE.md (core patterns only)  
**Customer Ready:** Yes, after Phase 7 escalation + CAPEC coverage completed
