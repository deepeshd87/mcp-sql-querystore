"""Data-value redaction tests (SECURITY.md §5, "Data values in diagnostic metadata").

The least-privilege login blocks reading tables, but query text and showplan XML
can still carry application values: literals in ad-hoc SQL, and the parameter
values a plan was compiled for (present even for parameterized queries). These
tests prove those values are removed before results leave the server, while the
details needed for diagnosis survive. No database is needed.
"""

import asyncio
import json
from unittest.mock import MagicMock, patch

import pytest

from mcp_sql_querystore import db, server
from mcp_sql_querystore.plan_parser import summarize_plan
from mcp_sql_querystore.redaction import (
    UNPARSEABLE_PLAN,
    redact_plan_xml,
    redact_rows,
    redact_sql_text,
    redaction_enabled,
)

# Sensitive values planted in the fixtures. None may survive redaction.
SSN = "123-45-6789"
CARD = "4111111111111111"
EMAIL = "jane.doe@example.com"
ACCOUNT_ID = "884213"
NAME = "O'Brien"

NS = "http://schemas.microsoft.com/sqlserver/2004/07/showplan"

# A realistic Query Store showplan for a PARAMETERIZED query
# (@ssn, @account). Values appear in ParameterCompiledValue, in a seek predicate
# constant, in StatementText, and in an implicit-conversion warning.
PARAMETERIZED_PLAN = f"""<?xml version="1.0" encoding="utf-16"?>
<ShowPlanXML xmlns="{NS}" Version="1.564" Build="16.0.1000.6">
 <BatchSequence><Batch><Statements>
  <StmtSimple StatementText="SELECT name, email FROM dbo.Customers WHERE ssn = @ssn AND account_id = @account AND region = N'TX'"
              StatementId="1" StatementSubTreeCost="0.0065704" StatementType="SELECT">
   <QueryPlan CachedPlanSize="24">
    <MissingIndexes>
     <MissingIndexGroup Impact="88.1">
      <MissingIndex Database="[App]" Schema="[dbo]" Table="[Customers]">
       <ColumnGroup Usage="EQUALITY"><Column Name="[ssn]" ColumnId="4"/></ColumnGroup>
       <ColumnGroup Usage="INCLUDE"><Column Name="[email]" ColumnId="3"/></ColumnGroup>
      </MissingIndex>
     </MissingIndexGroup>
    </MissingIndexes>
    <Warnings>
     <PlanAffectingConvert ConvertIssue="Seek Plan"
        Expression="CONVERT_IMPLICIT(nvarchar(11),[App].[dbo].[Customers].[ssn],0)=N'{SSN}'"/>
    </Warnings>
    <RelOp PhysicalOp="Clustered Index Scan" LogicalOp="Clustered Index Scan" EstimatedTotalSubtreeCost="0.0065704">
     <IndexScan>
      <Predicate>
       <ScalarOperator ScalarString="[App].[dbo].[Customers].[ssn]=N'{SSN}' AND [App].[dbo].[Customers].[account_id]=({ACCOUNT_ID})">
        <Compare CompareOp="EQ">
         <ScalarOperator><Const ConstValue="N'{SSN}'"/></ScalarOperator>
         <ScalarOperator><Const ConstValue="({ACCOUNT_ID})"/></ScalarOperator>
        </Compare>
       </ScalarOperator>
      </Predicate>
     </IndexScan>
    </RelOp>
    <ParameterList>
     <ColumnReference Column="@account" ParameterDataType="int"
        ParameterCompiledValue="({ACCOUNT_ID})" ParameterRuntimeValue="({ACCOUNT_ID})"/>
     <ColumnReference Column="@ssn" ParameterDataType="nvarchar(11)"
        ParameterCompiledValue="N'{SSN}'"/>
    </ParameterList>
   </QueryPlan>
  </StmtSimple>
 </Statements></Batch></BatchSequence>
</ShowPlanXML>"""

AD_HOC_TEXT = (
    f"SELECT * FROM dbo.Payments WHERE card_number = '{CARD}' "
    f"AND email = N'{EMAIL}' AND last_name = N'O''Brien' "
    f"AND amount > 1500.75 AND token = 0x1A2B3C AND customer_id = {ACCOUNT_ID}"
)

SENSITIVE = (SSN, CARD, EMAIL, ACCOUNT_ID, "1500.75", "0x1A2B3C", "Brien")


def _assert_no_sensitive(text: str) -> None:
    for value in SENSITIVE:
        assert value not in text, f"sensitive value {value!r} leaked"


# --- Query text --------------------------------------------------------------


def test_ad_hoc_literals_removed():
    out = redact_sql_text(AD_HOC_TEXT)
    _assert_no_sensitive(out)


def test_query_shape_is_kept():
    out = redact_sql_text(AD_HOC_TEXT)
    for keep in ("SELECT", "dbo.Payments", "card_number", "email", "amount", ">"):
        assert keep in out


@pytest.mark.parametrize(
    "sql",
    [
        "SELECT col1, [col 2], @p1, #tmp3.x FROM dbo.t4 JOIN [Sales2024] s ON s.id5 = 1",
        'SELECT "Order Lines 2" FROM x',
    ],
)
def test_identifiers_containing_digits_are_kept(sql):
    out = redact_sql_text(sql)
    for ident in ("col1", "[col 2]", "@p1", "#tmp3", "dbo.t4", "[Sales2024]",
                  "id5", '"Order Lines 2"'):
        if ident in sql:
            assert ident in out
    assert "= 1" not in out


@pytest.mark.parametrize("literal", ["$100.50", "$1500", "€25.10", "£7"])
def test_money_literals_redacted(literal):
    out = redact_sql_text(f"SELECT * FROM t WHERE price = {literal}")
    assert literal not in out and literal[1:] not in out
    assert out.endswith("price = ?")


def test_dollar_inside_identifier_is_kept():
    assert redact_sql_text("SELECT x$1 FROM t") == "SELECT x$1 FROM t"


def test_bracketed_identifier_with_quote_is_not_treated_as_string():
    out = redact_sql_text("SELECT [it's] FROM t WHERE x = 'secret'")
    assert "[it's]" in out
    assert "secret" not in out


def test_unterminated_string_is_still_redacted():
    assert SSN not in redact_sql_text(f"SELECT 1 WHERE ssn = '{SSN}")


def test_values_in_comments_are_masked_but_comment_kept():
    out = redact_sql_text(f"/* app=billing user='{EMAIL}' */ SELECT 1 -- card='{CARD}'")
    assert "app=billing" in out
    assert EMAIL not in out and CARD not in out


def test_non_string_inputs_pass_through():
    assert redact_sql_text(None) is None
    assert redact_sql_text("") == ""
    assert redact_sql_text(42) == 42


# --- Showplan XML ------------------------------------------------------------


def test_parameterized_plan_values_removed():
    out = redact_plan_xml(PARAMETERIZED_PLAN)
    _assert_no_sensitive(out)
    assert "ParameterCompiledValue=\"(redacted)\"" in out
    assert "ParameterRuntimeValue=\"(redacted)\"" in out


def test_redacted_plan_is_valid_showplan_with_default_namespace():
    out = redact_plan_xml(PARAMETERIZED_PLAN)
    assert "ns0:" not in out
    assert f'xmlns="{NS}"' in out


def test_diagnostics_survive_redaction():
    """The summary the agent reasons over must be unchanged in substance."""
    before = summarize_plan(PARAMETERIZED_PLAN)
    after = summarize_plan(redact_plan_xml(PARAMETERIZED_PLAN))
    assert after["missing_indexes"] == before["missing_indexes"]
    assert after["clustered_index_scans"] == before["clustered_index_scans"] == 1
    assert after["estimated_subtree_cost"] == before["estimated_subtree_cost"]
    assert len(after["warnings"]) == len(before["warnings"]) == 1
    assert after["warnings"][0].startswith("implicit_conversion: CONVERT_IMPLICIT")
    _assert_no_sensitive(json.dumps(after))


def test_parameter_names_and_types_are_kept():
    out = redact_plan_xml(PARAMETERIZED_PLAN)
    assert 'Column="@ssn"' in out and 'ParameterDataType="nvarchar(11)"' in out


def test_unparseable_plan_is_withheld_not_returned_raw():
    broken = f"<ShowPlanXML><ParameterList ParameterCompiledValue=\"N'{SSN}'\">"
    out = redact_plan_xml(broken)
    assert out == UNPARSEABLE_PLAN
    assert SSN not in out


# --- Enforcement at the choke point (db.run_query) ---------------------------


class _Cursor:
    description = [("query_id",), ("query_sql_text",), ("query_text_sample",), ("query_plan",)]

    def execute(self, *a, **k):
        return None

    def fetchall(self):
        return [(7, AD_HOC_TEXT, AD_HOC_TEXT[:60], PARAMETERIZED_PLAN)]


def _patch_cursor():
    cm = MagicMock()
    cm.__enter__.return_value = _Cursor()
    cm.__exit__.return_value = False
    return patch.object(db, "get_cursor", return_value=cm)


def test_run_query_redacts_by_default(monkeypatch):
    monkeypatch.delenv("MCP_SQL_REDACT", raising=False)
    assert redaction_enabled()
    with _patch_cursor():
        rows = db.run_query("SELECT 1 AS x", tool="t")
    _assert_no_sensitive(json.dumps(rows))
    assert rows[0]["query_id"] == 7  # non-text columns untouched


@pytest.mark.parametrize("value", ["off", "OFF", "false", "0", "no"])
def test_redaction_can_be_disabled_explicitly(monkeypatch, value):
    monkeypatch.setenv("MCP_SQL_REDACT", value)
    with _patch_cursor():
        rows = db.run_query("SELECT 1 AS x", tool="t")
    assert SSN in rows[0]["query_plan"]


@pytest.mark.parametrize("value", ["on", "yes", "typo", ""])
def test_any_other_setting_keeps_redaction_on(monkeypatch, value):
    """Fail-closed: only an explicit 'off'-style value disables redaction."""
    monkeypatch.setenv("MCP_SQL_REDACT", value)
    assert redaction_enabled()


def test_redact_rows_ignores_unrelated_columns():
    rows = [{"name": f"'{SSN}'", "query_sql_text": f"WHERE x = '{SSN}'"}]
    redact_rows(rows)
    assert rows[0]["name"] == f"'{SSN}'"  # not a text/plan column
    assert SSN not in rows[0]["query_sql_text"]


# --- End to end through the MCP tool -----------------------------------------


def test_execution_plan_tool_returns_no_values(monkeypatch):
    monkeypatch.delenv("MCP_SQL_REDACT", raising=False)
    with _patch_cursor():
        content = asyncio.run(server.call_tool(
            "get_query_execution_plan",
            {"database_name": "App", "query_id": 7, "include_xml": True},
        ))
    payload = json.loads(content[0].text)
    _assert_no_sensitive(content[0].text)
    assert payload["data_redaction"] == "on"
    assert "untrusted" in payload["content_notice"]
    assert payload["plans"][0]["summary"]["missing_indexes"][0]["table"] == "[Customers]"
