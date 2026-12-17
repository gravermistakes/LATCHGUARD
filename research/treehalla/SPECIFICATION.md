# TREEHALLA — Comparative Implementation Plan

**Project:** LATCHGUARD  
**Classification:** Experimental architecture and comparative systems research  
**License:** MPL-2.0  
**Reference:** github.com/gravermistakes/LATCHGUARD  
**Verified public baseline:** `07c7ab1d9f2c9808438cd2e6fdea1ee1f2b7b528`  
**Proposed branch:** `research/treehalla`

> **For implementing agents:** Execute independently testable deliverables in order. Record failing tests before implementation, passing tests afterward, and disclose anomalies, uncertainties and incomplete work.

## 1. Objective

Determine whether Odin, independently or in conjunction with an embedded Prolog engine, offers a preferable implementation substrate for LATCHGUARD.

Evaluate correctness, security, maintainability, auditability, dependency footprint, execution performance and distribution simplicity against the existing Rust and SWI-Prolog implementations.

This is an empirical investigation. No implementation is designated the winner in advance.

## 2. Architectural principles

- The authorization specification is canonical. Implementations are replaceable.
- Authorization is distinct from alignment, agent autonomy and runtime isolation.
- The operator determines authority.
- Agents receive explicit disclosure of their authorized capabilities.
- Security must not depend upon concealment of authorization boundaries.
- Independent verification must remain separate from implementation.
- Architectural simplicity is a measurable engineering consideration.
- Additional languages and dependencies must justify their inclusion.

## 3. Scope and restrictions

- Do not modify existing production authorization behavior.
- Do not merge experimental implementations into `main`.
- Do not modify, reset or overwrite concurrent Goose integration work.
- Use an isolated branch or worktree derived from the verified baseline.
- Preserve existing Rust, SWI-Prolog and historical verification evidence.
- Do not publish packages, releases or marketplace entries.
- Do not introduce paid inference requirements.
- Do not expand the existing supported command catalog.
- Do not introduce Roc or Futhark during this investigation.
- Do not claim production readiness solely on the basis of passing benchmarks.

The existing Tier I host acceptance suite is relevant to subsequent integration. Preserve it unchanged. Obtain and inspect the current suite from the operator's workspace before making claims about its coverage.

## 4. Language and dependency charter

### Primary languages

- **Odin:** experimental native enforcement and systems implementation.
- **Prolog:** declarative authorization semantics.
- **Perl:** independent conformance and comparative verification.
- **Rust:** incumbent and experimental controls.
- **Haskell:** secondary functional implementation comparison.
- **POSIX shell:** minimal build and installation orchestration.
- **C:** minimal interoperability shims where required.

### Dependency requirements

Prefer standard libraries and directly inspectable dependencies.

All external libraries must have recorded upstream sources, licenses, versions or commit identifiers, and integrity checksums.

No automatic dependency substitutions. No unpinned production dependencies. No opaque binary downloads.

Use Odin's core library for JSON, allocation and systems facilities where practical. Do not introduce a third-party serialization framework without demonstrating necessity.

Existing Python verification infrastructure may be executed for historical reproduction and parity establishment. Do not introduce new Python implementation or testing code.

## 5. Comparative configurations

| ID | Enforcement substrate | Policy implementation | Integration |
|---|---|---|---|
| R0 | Existing Rust | Native Rust | Existing architecture |
| R1 | Optimized Rust | Native Rust | Existing architecture |
| R2 | Minimal Rust | Native Rust | Matched lightweight architecture |
| P0 | Existing SWI-Prolog | SWI-Prolog | Existing architecture |
| O0 | Odin | Native Odin | Matched lightweight architecture |
| T1 | Odin | Trealla | Isolated process |
| T2 | Odin | Trealla | Embedded |
| X1 | Odin | XSB | Isolated process |
| X2 | Odin | XSB | Embedded |
| H0 | Haskell | Native Haskell | Matched lightweight architecture |
| R3 | Rust | Trealla | Embedded |

### Execution priority

1. Establish R0 and P0 controls.
2. Establish independent Perl verification.
3. Implement R1, R2 and O0.
4. Implement T1 and T2.
5. Implement X1 and investigate X2.
6. Implement H0 and R3 as secondary comparative controls.

Do not begin all configurations simultaneously.

An unavailable or unsuitable integration must be reported as blocked or unsupported, not silently omitted or simulated.

## 6. Proposed repository layout

    research/treehalla/
      README.md
      SPECIFICATION.md
      DECISIONS.md
      Makefile
      toolchains.lock
      dependencies.lock
      common/
        authorization-contract.md
        protocol-contract.md
        policy.pl
      odin/
        core/
        protocol/
        hook/
        service/
        engines/
          native/
          trealla/
          xsb/
      controls/
        rust/
        haskell/
      tests/
        fixtures/
        lib/
        policy.t
        protocol.t
        hook.t
        faults.t
        lifecycle.t
        differential.t
      benchmarks/
        run.pl
        methodology.md
        results/
      evidence/
      licenses/

This layout is proposed. Adapt it only where required by actual compiler or packaging conventions. Record deviations in `DECISIONS.md`.

Do not duplicate existing production implementations unnecessarily. R0 and P0 should build from their existing source trees.

## 7. Canonical authorization contract

Preserve the existing v0.2.0 authorization behavior.

### Policy format

    {
      "version": 1,
      "allow": [
        "pwd",
        "git status",
        "git status --short",
        "printf LATCHGUARD_OK"
      ]
    }

Requirements:

- Policy root must be a JSON object.
- Exactly two fields: `version` and `allow`.
- Version must be integer 1.
- Allow must be an array of strings.
- Maximum 64 entries.
- Maximum 128 bytes per entry.
- Maximum policy size: 65,536 bytes.
- Duplicate object keys are invalid.
- Duplicate command entries are invalid.
- Missing or unknown fields invalidate the policy.
- Unsupported commands invalidate the entire policy.
- Empty allow arrays are valid and deny every request.
- Policy must resolve from the trusted installation root, never the agent's working directory.
- Policy must be re-read and fully validated for every authorization decision.

Supported literal command forms:

    pwd
    git status
    git status --short
    printf <token>

The token must contain one or more ASCII letters, digits or underscores.

No shell expansion, normalization, wildcard matching, command rewriting or implicit grants.

Authorization operates on decoded strings using exact, case-sensitive equality.

### Internal decision model

Every candidate shall distinguish three internal outcomes:

    Permit
    Deny
    Unavailable

Permit means the request matches the validated operator policy.

Deny means the policy is available but does not authorize the request.

Unavailable means a required policy, protocol, runtime or engine operation failed.

No error condition may become a permit.

### External behavior

Preserve the existing hook contract:

| Outcome | Exit status | Stdout | Stderr |
|---|---:|---|---|
| Permit | 0 | Ordinary `{}` response | Empty |
| Deny | 2 | Empty | Scope denial |
| Unavailable | 2 | Empty | Authorization unavailable |

Preserve exact newline and message formatting where required by the existing comparison suite.

A permit must remain a no-op with respect to host permissions. It must not override a host denial.

### Disclosure

Preserve the existing session-start scope notice and `--scope` interface.

The notice must list every authorized command from a fully validated policy.

Denials display the first eight permitted entries and count any remaining entries.

Unavailable policy must not advertise capabilities.

Do not introduce an operator option to conceal authorization scope.

## 8. Protocol compatibility

The existing Claude Code adapter receives a `PreToolUse` JSON event.

The event is decoded and reduced to the tool name and command before authorization.

Preserve the existing private stdio MCP interface:

- MCP initialization.
- Initialized notification.
- Tool enumeration exposing `authorize`.
- Invocation of `authorize` with `tool_name` and `command`.
- Existing permit and denial representations.
- Existing handling of malformed requests and service failures.

Use the pinned Rust and SWI-Prolog source and existing comparison fixtures as the authoritative wire contract.

The experimental implementation need not implement unrelated MCP capabilities.

Do not introduce public network listeners.

Required bounds:

- Hook input: 1,048,576 bytes maximum.
- Policy input: 65,536 bytes maximum.
- Read at most one byte beyond each limit to detect overflow.
- Reject oversized input completely; never authorize a truncated prefix.
- Preserve the existing eight-second private-service deadline and fifteen-second host-hook deadline.
- Validate all engine responses before accepting a permit.

Document and independently test any additional RPC framing, response-size or allocation bounds introduced by a candidate.

## 9. Odin implementation requirements

### Memory management

Prefer request-scoped allocation with explicitly managed lifetimes.

- Bound allocations associated with externally supplied data.
- Retain array and slice bounds checking in all eligible builds.
- Avoid unnecessary raw pointers and pointer arithmetic.
- Validate integer conversions and size calculations.
- Maintain explicit ownership of foreign allocations.
- Ensure allocated data cannot outlive its owning arena or engine.
- Check allocation, I/O and foreign-function errors.
- Release resources on success, denial, failure and timeout.

An arena is a lifetime-management strategy, not proof of memory safety. The Prolog engine's internal allocations must be evaluated separately.

### JSON

Investigate the pinned Odin standard-library JSON implementation.

Typed deserialization alone must not be assumed equivalent to the existing strict policy parser.

Explicitly verify:

- Duplicate and unknown keys.
- Missing required fields.
- Integer overflow.
- Wrong numeric types.
- Invalid UTF-8.
- Embedded and trailing NUL bytes.
- Trailing JSON values.
- Excessive nesting.
- Object-versus-array distinctions.
- Allocation failures.

Do not rely upon default parser behavior without evidence.

### Filesystem and processes

Reject nonregular policy files without blocking indefinitely.

Prefer descriptor-based file validation and bounded reads to avoid relying solely on a pathname metadata check.

Preserve the trusted-installation-root requirement.

When subprocesses are used, verify termination, reaping and absence of leaked child processes following timeouts.

Never execute the proposed agent command inside the authorization service.

## 10. Prolog integration requirements

Establish a narrow, engine-independent interface conceptually equivalent to:

    initialize(trusted_engine_configuration)
    authorize(validated_policy, validated_request)
    reset_or_discard_request_state()
    shutdown()

Actual signatures must be documented in the implementation.

### Common policy

Use a small portable Prolog predicate for the exact authorization decision.

Illustrative semantic contract:

    permitted(Allowed, Command) :-
        member(Command, Allowed).

The surrounding implementation must independently establish the required data types, supported command catalog, policy validity and exact tool-name semantics before evaluation.

Use appropriate deterministic matching and ensure no variable unification can authorize an unintended request.

### Foreign-language boundary

Agent-controlled strings are data, never executable Prolog source.

Do not construct arbitrary queries by concatenating untrusted command strings into Prolog goals.

Prefer typed term construction through the engine API. Where unavailable, use a narrowly specified and independently tested data representation consumed by a fixed trusted predicate.

Treat malformed results, engine exceptions, unexpected result multiplicity and inability to establish a valid decision as unavailable.

### Trealla

Use the official pinned Trealla C interface.

Establish:

- Engine creation and destruction.
- Trusted predicate loading.
- Data transfer into the fixed authorization predicate.
- Deterministic result extraction.
- Memory ownership and cleanup.
- Timeout and engine failure behavior.

Implement the isolated subprocess configuration first.

The embedded engine must run inside a bounded authorization service with an external watchdog capable of terminating the entire service process. Do not assume that an arbitrary in-process foreign call is safely interruptible.

### XSB

Use the official XSB C interface or supported executable interface.

Implement the isolated configuration first, followed by embedding only where supported by the pinned build.

Prevent policy facts or tabled results from persisting across policy changes unless invalidation correctness is independently established.

Do not enable advanced tabling or recursive authorization semantics merely to favor XSB in the comparison.

The existing literal policy is the common benchmark. More expressive policy workloads belong to subsequent research.

## 11. Independent Perl verification

Implement the conformance suite independently from the candidate authorization logic.

Prefer core Perl modules, including:

- `Test::More`
- `JSON::PP`
- `IPC::Open3`
- `IO::Select`
- `IO::Socket::INET`
- `File::Temp`
- `Digest::SHA`
- `Time::HiRes`
- `POSIX`

Use strict mode, warnings and explicit failure handling.

Use TAP for machine-readable test reporting.

Do not derive expected results from whichever implementation is being tested.

Represent expected outcomes in an independently reviewed fixture corpus.

### Required coverage

Reproduce the existing verification coverage:

- 31 native Rust regression tests.
- 39 SWI-Prolog policy acceptance cases.
- 52 cross-implementation hook cases.
- Five existing invalid-policy configurations.
- Existing timeout-cleanup tests.
- Existing four-decision session demonstration.
- Existing host acceptance behavior where the candidate supplies a compatible adapter.

The existing Rust native tests are retained as native tests, not rewritten simply to eliminate Python.

### Additional verification

Add explicit tests for:

- Empty and maximum-size valid policies.
- Valid inputs exactly at each byte limit.
- Inputs one byte beyond each limit.
- Duplicate keys and duplicate entries.
- Invalid Unicode and embedded NUL handling.
- Policy replacement and revocation between consecutive requests.
- Working-directory independence.
- Missing, inaccessible and nonregular policy files.
- Missing executables and engine libraries.
- Malformed, incomplete and unexpected service responses.
- Engine exceptions, timeouts and crashes.
- Allocation exhaustion under configured limits.
- Child-process cleanup.
- Repeated requests without stale authorization state.
- Concurrent execution where supported.

Run all differential tests in disposable installations without personal credentials, production resources or paid inference.

### Python retirement

Do not remove existing Python tests until independent Perl parity has been demonstrated and approved.

After approval, archive the historical Python verification infrastructure, reproduction instructions and associated evidence in a checksummed ZIP.

Retire it from active development only as a separate authorized change.

## 12. Comparative benchmarking

Security correctness is an eligibility gate, not a weighted performance metric.

An implementation failing any required authorization invariant is ineligible for production selection.

### Measurement categories

| Metric | Required measurement |
|---|---|
| Executable size | Exact bytes, stripped and unstripped |
| Distribution footprint | Executables, libraries and required runtime assets |
| Dependency footprint | Direct and transitive dependencies |
| Trusted computing base | Required security-sensitive components |
| Startup latency | Median, p95 and p99 |
| Authorization latency | Cold and persistent-service measurements |
| Throughput | Requests per second |
| Memory | Idle and peak RSS |
| Allocation | Counts and allocated bytes where measurable |
| Compilation | Clean and incremental build times |
| Source complexity | Production code, verification code and FFI separately |
| Reliability | Conformance and fault-injection results |
| Maintainability | Documented architectural review |

### Benchmark controls

- Use the same machine, operating system and hardware configuration.
- Record CPU model, architecture, kernel, compiler versions and library revisions.
- Record every compilation command and optimization setting.
- Compare equivalent security behavior.
- Retain Odin bounds checking.
- Do not remove validation or timeout handling to improve results.
- Distinguish static linking from dynamic linking.
- Include interpreter and runtime libraries in deployment-footprint measurements.
- Separate native authorization cost from transport and process-startup cost.
- Test the existing Rust build and properly optimized release builds.
- Compare R2 with O0 using equivalent lightweight protocol architecture.
- Compare T2 with R3 to isolate enforcement-language differences around Trealla.
- Compare T1 with T2 and X1 with X2 to isolate integration architecture.
- Use identical inputs and verify identical decisions.
- Interleave implementation runs to reduce systematic ordering bias.

### Minimum samples

- 1,000 cold invocations per eligible configuration.
- 10,000 authorization requests per persistent-service configuration.
- Separate permitted, denied and unavailable workloads.
- At least three independent benchmark batches.
- Report warmup exclusions and measurement methodology.

Do not extrapolate authorization performance from unrelated general-purpose language benchmarks.

Preserve raw measurements as machine-readable CSV or JSON, together with the analysis procedure.

## 13. Implementation deliverables

### TH01 — Baseline and independent verification

- [ ] Record the exact source and toolchain revisions.
- [ ] Reproduce Rust and SWI-Prolog controls.
- [ ] Establish the Perl fixture corpus and conformance runner.
- [ ] Verify that deliberately incorrect fixture implementations fail.
- [ ] Demonstrate parity against both existing implementations.
- [ ] Commit the passing verification infrastructure independently.

Expected result: an independent, reproducible comparison oracle.

### TH02 — Native Odin and Rust controls

- [ ] Establish matched external interfaces for O0 and R2.
- [ ] Add failing policy and protocol conformance tests.
- [ ] Implement strict parsing, policy loading and authorization.
- [ ] Implement host-compatible hook and scope interfaces.
- [ ] Verify resource cleanup and failure handling.
- [ ] Establish R1 optimized builds.
- [ ] Run comparative baseline measurements.
- [ ] Commit each independently passing implementation.

Expected result: direct evidence comparing Odin and Rust without introducing a Prolog engine.

### TH03 — Trealla integration

- [ ] Pin and verify the Trealla source.
- [ ] Establish a minimal independent engine integration test.
- [ ] Implement T1 using an isolated process.
- [ ] Establish complete conformance.
- [ ] Implement T2 using the supported native interface.
- [ ] Verify foreign-memory ownership and engine lifecycle.
- [ ] Test watchdog termination and fail-closed behavior.
- [ ] Commit passing configurations independently.

Expected result: evidence concerning Odin–Trealla feasibility, correctness, footprint and performance.

### TH04 — XSB and secondary controls

- [ ] Pin and verify XSB source and licensing.
- [ ] Implement X1 using an isolated process.
- [ ] Investigate and implement X2 where supported.
- [ ] Verify policy reload and absence of stale inference state.
- [ ] Establish H0 as an independent functional comparison.
- [ ] Establish R3 using the same Trealla revision as T2.
- [ ] Record infeasible configurations explicitly.
- [ ] Commit each passing configuration independently.

Expected result: broader evidence distinguishing implementation language, policy engine and integration architecture.

### TH05 — Comparative evaluation

- [ ] Run the complete independent conformance suite.
- [ ] Conduct sanitizer, memory diagnostic and fuzz testing where supported.
- [ ] Document diagnostic coverage limitations for each toolchain.
- [ ] Measure all eligible configurations under matched conditions.
- [ ] Preserve raw results and reproduction commands.
- [ ] Produce a comparative architecture report.
- [ ] Recommend a production candidate without changing the production implementation.

Expected result: a defensible, evidence-based architectural decision.

## 14. Proposed evaluation rubric

Only configurations satisfying mandatory correctness and failure-handling gates are eligible.

| Criterion | Weight |
|---|---:|
| Security assurance and correctness | 25% |
| Auditability and comprehensibility | 20% |
| Runtime reliability | 15% |
| Dependency and distribution footprint | 10% |
| Execution performance | 10% |
| Deployment portability | 10% |
| Policy extensibility | 5% |
| Maintenance burden | 5% |

Document the evidence behind every score.

Do not invent numerical scores for unmeasured properties.

## 15. Trusted-boundary limitations

Treehalla inherits the existing LATCHGUARD distinction between tool authorization and process isolation.

A verified authorization service does not establish that every action performed by a harness passes through it.

Direct host execution, alternative tools, MCP services, disabled hooks and other execution surfaces must be separately evaluated at the host-integration layer.

In particular, an optional Goose launcher is not equivalent to mandatory host-wide enforcement.

Document required operator-controlled configuration, filesystem permissions, executable resolution and runtime isolation.

Do not claim that Treehalla prevents direct invocation of an unrestricted host binary.

## 16. Completion criteria

Return:

- Exact experimental branch and commit identifiers.
- Toolchain and dependency inventory.
- Implemented and blocked configuration register.
- Independent verification results.
- Raw benchmark data.
- Memory diagnostics and known coverage gaps.
- Reproduction instructions.
- Comparative architectural assessment.
- Recommended next steps.

Explicitly identify every deviation from the specification.

The final report must distinguish observed facts, experimentally supported conclusions and untested hypotheses.

A production migration requires separate authorization from Anja Evermoor.

**End of specification.**