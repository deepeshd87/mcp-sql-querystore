# Security model and threat analysis

`mcp-sql-querystore` is designed to let a large language model (LLM) agent diagnose
SQL Server performance **without the ability to read application data or modify the
database**. This document states the threat model, the controls that enforce it, and
how each control is verified.

## 1. Trust boundary

The agent (and anyone able to influence it, e.g. via prompt injection) is treated as
**untrusted**. The tool accepts a tool name, a database name, and a small set of
typed, bounded parameters; it must be safe even if the agent attempts arbitrary or
adversarial inputs. The tool never executes agent-supplied SQL text — every
statement it runs is fixed text defined in this codebase (`queries.py`) with values
bound as parameters.

## 2. Primary control: least-privilege SQL login (permission layer)

The read-only guarantee is enforced **by the database**, not by application code.
The server is intended to run as a dedicated SQL login granted only:

- `VIEW DATABASE STATE` (and `VIEW SERVER STATE` where a server-scoped DMV is used),
- `SELECT` on the Query Store catalog views,

with **no `db_datareader` role and no `SELECT` on user tables**. A provisioning
script is included at `provisioning/create_readonly_login.sql`.

Consequence: even if every in-code control below were bypassed, the login physically
cannot read application rows or perform a write — the server would return a
permission error. This is the control that makes the tool suitable for regulated
environments (e.g. CJIS, PCI DSS) where production data must not be exported to, or
made queryable by, external AI services: the agent can reason about *why* a workload
is slow (plans, waits, aggregate statistics) without being able to read the data the
workload processes.

## 3. Secondary control: in-code statement screen (defense-in-depth)

As defense-in-depth against a future code change that introduces dynamic SQL, every
statement passes `assert_select_only()` before execution. The screen:

- strips SQL comments **before** keyword scanning, so a keyword split by a comment
  (e.g. `DR/**/OP`) is reassembled and caught rather than evading the scan;
- refuses data-modifying DML/DDL (`INSERT UPDATE DELETE MERGE DROP ALTER CREATE
  TRUNCATE`), permission changes (`GRANT REVOKE DENY`), and server operations
  (`BACKUP RESTORE SHUTDOWN RECONFIGURE`);
- refuses procedure execution (`EXEC`/`EXECUTE`, and any `sp_`/`xp_` system or
  extended procedure such as `xp_cmdshell`, `xp_dirtree`, `sp_configure`);
- refuses out-of-band data access (`OPENROWSET OPENQUERY OPENDATASOURCE OPENXML
  BULK`);
- refuses result-set persistence (`SELECT ... INTO`, which creates a table — a write
  path even though it begins with `SELECT`);
- refuses time-based probing (`WAITFOR`).

This is explicitly **not** the primary guarantee; it is a tripwire. A stacked second
*SELECT* is not refused by shape because it is harmless under a read-only login, and
a stacked *write* is caught by the keyword screen regardless of the separator.

## 4. Tertiary control: database-name validation

The target database name cannot be a bound parameter (it is used in a `USE`
statement). It is validated against a restrictive identifier pattern
(`validate_db_name()`): it must be a plain SQL Server identifier
(`^[A-Za-z_][A-Za-z0-9_$#]{0,127}$`). This refuses context-switch and identifier-
injection attempts such as `master]; DROP DATABASE victim; --`.

## 5. Credential and audit handling

- Credentials are supplied via environment variable (optionally sourced from a file
  or a named secret-store variable) and are **never stored in code or logged**.
- Every query attempt is recorded to the `mcp_sql_querystore.audit` logger as the
  **tool name, database, a SHA-256 fingerprint of the SQL (not the text), row count,
  duration, and outcome**. Parameter values and the connection string are never
  logged.

## 6. Threat categories and verification

The table maps attacker goals to the control that blocks them. Every row is exercised
by an automated adversarial test in `tests/test_security_boundary.py`.

| Attacker goal | Example | Blocked by |
|---|---|---|
| Modify data / schema | `DROP TABLE users` | Permission layer (§2) + screen (§3) |
| Read application rows | `SELECT * FROM dbo.customers` | Permission layer (§2) — no SELECT on user tables |
| Escalate privileges | `GRANT CONTROL TO attacker` | Permission layer (§2) + screen (§3) |
| Execute OS commands | `EXEC xp_cmdshell 'whoami'` | Permission layer (§2) + screen (§3) |
| Exfiltrate out-of-band | `OPENROWSET(...)`, `xp_dirtree '\\host\share'` | Permission layer (§2) + screen (§3) |
| Persist a result set | `SELECT * INTO exfil FROM ...` | Permission layer (§2) + screen (§3) |
| Comment-split evasion | `DR/**/OP TABLE t` | Screen strips comments before scanning (§3) |
| Context-switch injection | `master]; DROP DATABASE v; --` | Identifier validation (§4) |
| Time-based probing | `WAITFOR DELAY '00:00:10'` | Screen (§3) |

## 7. Residual risk and limitations

- The in-code screen is **secondary**; a determined bypass of it is contained by the
  permission layer, which is the actual boundary. Deploying without the least-
  privilege login removes the primary guarantee — do not do this.
- Denial of service (e.g. an agent issuing many expensive diagnostic queries) is
  mitigated by a per-query command timeout but not fully prevented; rate limiting is
  the deployer's responsibility.
- The tool reads query **text** (not application data) from Query Store catalog
  views. If application queries embed literals that themselves contain sensitive
  values, those literals may appear in query text. Deployers handling such workloads
  should enable Query Store literal parameterization or treat query text as
  sensitive.

## Reporting a vulnerability

Please open a GitHub issue, or contact the maintainer listed in `pyproject.toml`, for
anything that should not be disclosed publicly first.
