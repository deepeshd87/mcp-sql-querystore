# Changelog

All notable changes to this project are documented here. This project adheres to
semantic versioning.

## [0.3.0] - Unreleased

### Security
- **Data-value redaction, on by default.** Query text and showplan XML can carry
  application values even under a least-privilege login: literals in ad-hoc
  statements, and the compiled parameter values Query Store keeps in plans for
  *parameterized* queries (`ParameterCompiledValue` / `ParameterRuntimeValue`, plus
  `ScalarString`, `Const`, `StatementText` and warning expressions). These are now
  replaced with placeholders in `run_query()`, the single path every tool uses.
  Names, types, operators, costs, warnings and missing-index details are kept.
  Fail-closed on unparseable plans; only an explicit `MCP_SQL_REDACT=off` disables
  it. Results report `data_redaction`; the audit log records `redacted=yes|no`.
  New module `redaction.py`, new tests `tests/test_redaction.py` (30 tests).
- **Narrower provisioning.** `create_readonly_login.sql` no longer grants
  `VIEW SERVER STATE` (the tool uses no server-scoped DMVs, and that grant exposes
  SQL text and plans from every database). It grants
  `VIEW DATABASE PERFORMANCE STATE` on SQL Server 2022+ and `VIEW DATABASE STATE`
  on 2016–2019, chosen automatically. A guard stops the per-database block from
  running in a system database. Verified live on SQL Server 2022+ (integration
  suite passes as a login holding only `CONNECT SQL`, `CONNECT` and
  `VIEW DATABASE PERFORMANCE STATE`). The pre-2022 branch was not re-tested live;
  apart from dropping `VIEW SERVER STATE`, it is the grant v0.2.0 already used.
- **Untrusted-content notice.** Every result includes a `content_notice` telling
  the agent that query text and plans are workload data, not instructions.
- **SECURITY.md** gains sections on data values in metadata (§5), indirect prompt
  injection (§6), and a mapping to the OWASP MCP Top 10 (§9).

### Changed (behavior)
- Tool output now redacts literals and parameter values by default. Set
  `MCP_SQL_REDACT=off` to restore the previous output on non-sensitive instances.

## [0.2.0] - 2026-12-13

### Added
- **Single-plan parameter-sniffing detection.** `analyze_parameter_sniffing` now
  detects parameter sensitivity that manifests as a single cached plan with wide
  per-execution duration variance (high coefficient of variation), in addition to
  the existing multi-plan path. Each result is tagged with its `detection` path
  (`multi_plan` or `single_plan_variance`). New parameters: `cv_threshold`,
  `min_executions`. This closes a previously documented limitation.
- **Review-only remediation scripts.** `get_missing_index_impact` now returns a
  `suggested_ddl` (`CREATE NONCLUSTERED INDEX …`) for each recommendation, for a
  human to review and run. The tool remains strictly read-only and never executes
  the script; a `remediation_note` states this explicitly.
- **Adversarial security test suite** (`tests/test_security_boundary.py`): ~55
  attack patterns across nine categories (DML/DDL, privilege change, server
  operations, system/extended procedures, out-of-band data access, result-set
  persistence, time-based probing, comment/stacking evasion, and context-switch
  identifier injection), each asserted to be refused, plus confirmation that every
  shipped statement and all legitimate SELECTs still pass.
- **SECURITY.md** — documented threat model mapping attacker goals to the primary
  (least-privilege login), secondary (statement screen), and tertiary (identifier
  validation) controls, with verification references.

### Changed
- **Hardened the defense-in-depth statement screen** (`assert_select_only`): strips
  SQL comments before keyword scanning so a keyword split by a comment (e.g.
  `DR/**/OP`) is reassembled and caught; additionally refuses system/extended
  procedures (`sp_`/`xp_`), out-of-band data access (`OPENROWSET`, `OPENQUERY`,
  `OPENDATASOURCE`, `OPENXML`, `BULK`), result-set persistence (`SELECT … INTO`),
  and time-based probing (`WAITFOR`). The login's permissions remain the primary
  read-only guarantee; this screen is explicitly secondary.
- Aligned the version string across `pyproject.toml`, `server.json`, and
  `__init__.py` (previously drifted to 0.1.2 / 0.1.1 / 0.1.0 respectively).

## [0.1.2]
- Added clustered-index-scan counting to the plan summary.
- Added an observer-effect exclusion so the tool's own monitoring queries are not
  flagged as workload, and an execution-count floor on parameter-sniffing detection.