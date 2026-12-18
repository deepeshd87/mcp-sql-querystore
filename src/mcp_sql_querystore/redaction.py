"""Redact data values from query text and showplan XML before they reach the agent.

Why this exists
---------------
The least-privilege login (SECURITY.md §2) stops the agent from reading application
tables. But diagnostic metadata can still carry application *values*:

  * Query text in Query Store keeps literals from ad-hoc statements, e.g.
    ``WHERE ssn = '123-45-6789'``.
  * Showplan XML records the parameter values the plan was compiled for
    (``ParameterCompiledValue``, and ``ParameterRuntimeValue`` in actual plans).
    This happens EVEN FOR FULLY PARAMETERIZED QUERIES, so enabling forced
    parameterization does not remove it.
  * Showplan predicates and constants (``ScalarString``, ``Const/@ConstValue``,
    ``StatementText``, warning expressions) repeat those literals.

This module replaces those values with placeholders while keeping everything a
DBA needs for diagnosis: query shape, object and column names, operators, costs,
warnings, and missing-index details.

Fail-closed: if a plan cannot be parsed, the raw XML is NOT returned.

Redaction is ON by default. Set ``MCP_SQL_REDACT=off`` to disable it (for example
on a non-sensitive development instance where compiled parameter values help
diagnose parameter sniffing).
"""

from __future__ import annotations

import os
import re
import xml.etree.ElementTree as ET
from typing import Any

_SHOWPLAN_NS = "http://schemas.microsoft.com/sqlserver/2004/07/showplan"
# Keep the default namespace on re-serialisation instead of emitting "ns0:" prefixes.
ET.register_namespace("", _SHOWPLAN_NS)

STRING_PLACEHOLDER = "'?'"
NUMBER_PLACEHOLDER = "?"
PARAM_VALUE_PLACEHOLDER = "(redacted)"
UNPARSEABLE_PLAN = "<redacted: plan XML could not be parsed, so it was withheld>"

# Result columns that hold query text or plan XML. run_query() applies redaction
# to these by name, so every tool is covered from a single choke point.
TEXT_COLUMNS = frozenset({"query_sql_text", "query_text_sample"})
PLAN_COLUMNS = frozenset({"query_plan"})

_OFF_VALUES = {"0", "off", "false", "no", "disabled"}


def redaction_enabled() -> bool:
    """Read the setting on each call so tests and deployers can change it live."""
    return os.environ.get("MCP_SQL_REDACT", "on").strip().lower() not in _OFF_VALUES


# --- Query text --------------------------------------------------------------

# A numeric literal: not preceded by an identifier character (so "table1", "@p1",
# "#t2", "x$3" and "dbo.x4" are untouched) and not followed by one. Covers
# integers, decimals, exponents, and money literals with a currency prefix
# ($100.50, €5); the prefix is consumed so the whole literal becomes "?".
_NUMBER = re.compile(
    r"(?<![\w@#$.])[$€£¥]?(?:\d+\.?\d*|\.\d+)(?:[eE][+-]?\d+)?(?![\w.])"
)
_HEX = re.compile(r"(?<![\w@#$])0[xX][0-9A-Fa-f]+(?!\w)")


def redact_sql_text(text: Any) -> Any:
    """Replace string, numeric, and binary literals in T-SQL text with placeholders.

    Bracketed ``[identifiers]``, double-quoted ``"identifiers"`` and comments are
    preserved; string literals (including N'...' and doubled '' escapes) become
    ``'?'``. Non-string input is returned unchanged.
    """
    if not isinstance(text, str) or not text:
        return text

    out: list[str] = []
    code: list[str] = []  # pending code segment (outside strings/identifiers/comments)

    def flush_code() -> None:
        if code:
            segment = "".join(code)
            segment = _HEX.sub(NUMBER_PLACEHOLDER, segment)
            segment = _NUMBER.sub(NUMBER_PLACEHOLDER, segment)
            out.append(segment)
            code.clear()

    i, n = 0, len(text)
    while i < n:
        ch = text[i]
        nxt = text[i + 1] if i + 1 < n else ""

        if ch == "'":
            # String literal; '' is an escaped quote inside it.
            j = i + 1
            while j < n:
                if text[j] == "'":
                    if j + 1 < n and text[j + 1] == "'":
                        j += 2
                        continue
                    break
                j += 1
            flush_code()
            out.append(STRING_PLACEHOLDER)
            i = j + 1
        elif ch == "[":
            j = i + 1
            while j < n:
                if text[j] == "]":
                    if j + 1 < n and text[j + 1] == "]":
                        j += 2
                        continue
                    break
                j += 1
            flush_code()
            out.append(text[i : j + 1])
            i = j + 1
        elif ch == '"':
            j = text.find('"', i + 1)
            j = n - 1 if j == -1 else j
            flush_code()
            out.append(text[i : j + 1])
            i = j + 1
        elif ch == "-" and nxt == "-":
            j = text.find("\n", i)
            j = n if j == -1 else j
            flush_code()
            out.append(redact_comment(text[i:j]))
            i = j
        elif ch == "/" and nxt == "*":
            j = text.find("*/", i + 2)
            j = n if j == -1 else j + 2
            flush_code()
            out.append(redact_comment(text[i:j]))
            i = j
        else:
            code.append(ch)
            i += 1
    flush_code()
    return "".join(out)


def redact_comment(comment: str) -> str:
    """Comments are kept (they help identify the calling app), but quoted values
    inside them are masked: they are written by the application and can carry data
    just like literals."""
    return re.sub(r"'(?:[^']|'')*'?", STRING_PLACEHOLDER, comment)


# --- Showplan XML ------------------------------------------------------------

# Attributes whose value is a parameter value, replaced outright.
_PARAM_VALUE_ATTRS = ("ParameterCompiledValue", "ParameterRuntimeValue")
# Attributes holding T-SQL fragments, literals masked with redact_sql_text().
_SQL_FRAGMENT_ATTRS = ("StatementText", "ParameterizedText", "ScalarString", "Expression")


def redact_plan_xml(plan_xml: Any) -> Any:
    """Return showplan XML with parameter values and literals removed.

    Fail-closed: on a parse error the plan is withheld rather than returned raw.
    """
    if not isinstance(plan_xml, str) or not plan_xml.strip():
        return plan_xml
    try:
        root = ET.fromstring(plan_xml)
    except ET.ParseError:
        return UNPARSEABLE_PLAN

    for elem in root.iter():
        attrs = elem.attrib
        for name in _PARAM_VALUE_ATTRS:
            if name in attrs:
                attrs[name] = PARAM_VALUE_PLACEHOLDER
        for name in _SQL_FRAGMENT_ATTRS:
            if name in attrs:
                attrs[name] = redact_sql_text(attrs[name])
        if elem.tag.endswith("}Const") and "ConstValue" in attrs:
            attrs["ConstValue"] = redact_sql_text(attrs["ConstValue"])
        # Catch-all: any other attribute carrying a quoted string literal.
        for name, value in list(attrs.items()):
            if "'" in value and name not in _PARAM_VALUE_ATTRS:
                attrs[name] = redact_sql_text(value)
        # Element text is not used by showplan, but mask it in case a future
        # schema version puts values there.
        if elem.text and elem.text.strip():
            elem.text = redact_sql_text(elem.text)

    return ET.tostring(root, encoding="unicode")


# --- Row-level helper used by db.run_query -----------------------------------


def redact_rows(rows: list[dict[str, Any]]) -> list[dict[str, Any]]:
    """Redact the known text/plan columns in place and return the rows."""
    for row in rows:
        for col in TEXT_COLUMNS.intersection(row):
            row[col] = redact_sql_text(row[col])
        for col in PLAN_COLUMNS.intersection(row):
            row[col] = redact_plan_xml(row[col])
    return rows
