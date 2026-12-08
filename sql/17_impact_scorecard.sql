-- ---------------------------------------------------------------------------
-- 17 - The impact scorecard.
--
-- Every claim this project makes about its own value already exists somewhere
-- as a measured row: the drift run, the eval run, the parity run, the
-- divergence verdicts, the contract compliance view. What did not exist is one
-- place that states them together, with the source object beside each number
-- and an explicit label saying whether it was MEASURED or is an ASSUMPTION.
--
-- That label is the point. A hackathon impact slide is usually a column of
-- confident figures with no provenance. Here the only assumption is the one a
-- reader can check against their own organisation -- how long a cross-team
-- metric question takes to settle today -- and it is labelled as such, next to
-- the measured latency it is compared with.
--
-- Recomputed on read. Nothing here is stored, so it cannot go stale.
-- ---------------------------------------------------------------------------

USE ROLE ACCOUNTADMIN;
USE DATABASE SUPPLY_CHAIN;
USE SCHEMA GOVERNANCE;

-- Normally created by scripts/analyst-parity.mjs; created here so a fresh rebuild does not depend on that run.
CREATE TABLE IF NOT EXISTS ANALYST_PARITY_RESULT (
  run_at TIMESTAMP_LTZ, question_id STRING, persona_role STRING, question STRING,
  should_answer BOOLEAN, expected_metric_ids STRING, analyst_sql STRING, metrics_found STRING,
  executed BOOLEAN, status STRING, detail STRING, latency_ms NUMBER, verified_query_used STRING)
  COMMENT = 'Cortex Analyst graded against the governed eval set, per persona role. Written by scripts/analyst-parity.mjs.';

CREATE OR REPLACE VIEW V_IMPACT_SCORECARD
  COMMENT = 'Measured outcomes of the governed ontology, one row per claim, each with its source object and a MEASURED/ASSUMPTION basis label. Recomputed on read.'
AS
WITH
drift AS (
  SELECT COUNT(*) AS bindings_tested, COUNT_IF(status = 'PASS') AS passed, MAX(value_spread) AS max_spread, MAX(run_at) AS run_at
    FROM METRIC_DRIFT_RESULT
   WHERE run_id = (SELECT run_id FROM METRIC_DRIFT_RESULT ORDER BY run_at DESC LIMIT 1)
),
-- Latest run that covered the WHOLE eval set. A partial debug run (scripts/eval.mjs --only ...)
-- previously became the headline: "50% (1 / 2)" on a two-question smoke test.
ev AS (
  SELECT * FROM AGENT_EVAL_RUN
   WHERE questions >= (SELECT COUNT(*) FROM AGENT_EVAL_QUESTION)
   ORDER BY run_at DESC LIMIT 1
),
par AS (
  SELECT COUNT(*) AS questions, COUNT_IF(status = 'MATCH') AS matched, COUNT_IF(status = 'AS_OF_GAP') AS as_of_gap, COUNT_IF(status = 'DIVERGE') AS diverged, MAX(run_at) AS run_at
    FROM AGENT_PARITY_RESULT
   WHERE run_id = (SELECT run_id FROM AGENT_PARITY_RESULT ORDER BY run_at DESC LIMIT 1)
),
dv AS (SELECT * FROM V_DIVERGENCE_IMPACT),
ct AS (SELECT * FROM V_CONTRACT_IMPACT),
-- Cortex Analyst graded over the same eval set, per persona (scripts/analyst-parity.mjs).
an AS (
  SELECT COUNT_IF(should_answer) AS questions, COUNT_IF(should_answer AND status = 'PASS') AS passed,
         COUNT_IF(NOT should_answer) AS refusals_expected, COUNT_IF(NOT should_answer AND status = 'PASS') AS refusals_correct,
         COUNT_IF(status = 'FAIL' AND detail ILIKE 'SQL not a governed%') AS ungoverned_blocked,
         ROUND(AVG(latency_ms)) AS mean_ms, MAX(run_at) AS run_at
    FROM ANALYST_PARITY_RESULT
   WHERE run_at = (SELECT MAX(run_at) FROM ANALYST_PARITY_RESULT)
),
-- The brief's problem, measured: spread of source-system answers to one question (sql/27).
src AS (
  SELECT MAX(IFF(is_governed, NULL, otd_value)) - MIN(IFF(is_governed, NULL, otd_value)) AS spread,
         COUNT_IF(NOT is_governed) AS sources
    FROM V_SOURCE_DEFINITION_SPREAD WHERE direction = 'OUTBOUND'
),
-- The one assumption. Four hours is a conservative reading of "someone
-- notices two decks disagree, two analysts reconcile, a steward rules" --
-- replace it with your own figure; every row that uses it says so.
baseline AS (SELECT 4.0 AS manual_reconciliation_hours)
SELECT * FROM (
  SELECT 1 AS ord, 'Consistency' AS pillar, 'Metric bindings resolving to the canonical value' AS measure,
         d.passed || ' / ' || d.bindings_tested AS value, 'MEASURED' AS basis,
         'METRIC_DRIFT_RESULT (run ' || TO_VARCHAR(d.run_at, 'YYYY-MM-DD') || ')' AS source_object FROM drift d
  UNION ALL
  SELECT 2, 'Consistency', 'Largest spread between personas on the same metric',
         TO_VARCHAR(d.max_spread), 'MEASURED', 'METRIC_DRIFT_RESULT' FROM drift d
  UNION ALL
  SELECT 3, 'Accuracy', 'Conversational eval pass rate (golden questions, run as each persona)',
         ROUND(e.accuracy * 100, 1) || '% (' || e.passed || ' / ' || e.questions || ')', 'MEASURED',
         'AGENT_EVAL_RUN (' || e.resolver_model || ')' FROM ev e
  UNION ALL
  SELECT 4, 'Accuracy', 'Invented-metric questions correctly refused',
         e.refusals_correct || ' / ' || e.refusals_expected, 'MEASURED', 'AGENT_EVAL_RUN' FROM ev e
  UNION ALL
  SELECT 5, 'Accuracy', 'Cortex Agent reproduces the canonical definition (agent vs. app vs. registry SQL)',
         (p.matched + p.as_of_gap) || ' / ' || p.questions || ' reconciled, ' || p.diverged || ' diverge (' || p.as_of_gap || ' differ only by the governed as-of rule)', 'MEASURED', 'AGENT_PARITY_RESULT' FROM par p
  UNION ALL
  SELECT 6, 'Accuracy', 'Contract terms extracted correctly by AI_EXTRACT',
         ROUND(c.extraction_accuracy * 100, 1) || '% of fields', 'MEASURED', 'V_CONTRACT_EXTRACTION_ACCURACY' FROM ct c
  UNION ALL
  SELECT 7, 'Decisions', 'Suppliers the legacy definition wrongly clears',
         dv.false_passes || ' of ' || dv.suppliers || ' (compliant list inflated ' || ROUND(dv.compliant_list_inflation * 100) || '%)',
         'MEASURED', 'V_DIVERGENCE_IMPACT' FROM dv
  UNION ALL
  SELECT 8, 'Money', 'Claimable contract penalties on governed breaches',
         '$' || TRIM(TO_VARCHAR(c.penalty_exposure_usd, '999,999,999')) || ' across ' || c.breaches_governed || ' suppliers',
         'MEASURED', 'V_CONTRACT_IMPACT' FROM ct c
  UNION ALL
  SELECT 9, 'Money', 'Penalties hidden by the legacy definition (breached, shown compliant)',
         '$' || TRIM(TO_VARCHAR(c.penalty_missed_by_legacy_usd, '999,999,999')) || ' across ' || c.hidden_breaches || ' suppliers',
         'MEASURED', 'V_CONTRACT_IMPACT' FROM ct c
  UNION ALL
  SELECT 10, 'Governance', 'Contracts measuring OTD with the non-governed definition',
         c.definition_conflicts || ' of ' || c.contracts, 'MEASURED', 'V_CONTRACT_IMPACT' FROM ct c
  UNION ALL
  SELECT 11, 'Time', 'Mean time to a governed, persona-scoped answer',
         ROUND(e.mean_latency_ms / 1000, 1) || ' s (p95 ' || ROUND(e.p95_latency_ms / 1000, 1) || ' s)', 'MEASURED', 'AGENT_EVAL_RUN' FROM ev e
  UNION ALL
  SELECT 12, 'Time', 'Manual reconciliation of a disputed cross-team metric (baseline)',
         b.manual_reconciliation_hours || ' h', 'ASSUMPTION', 'replace with your own figure' FROM baseline b
  UNION ALL
  SELECT 13, 'Time', 'Speed-up versus the manual baseline',
         ROUND(b.manual_reconciliation_hours * 3600000 / NULLIF(e.mean_latency_ms, 0)) || 'x faster',
         'ASSUMPTION', 'row 11 measured / row 12 assumed' FROM ev e, baseline b  UNION ALL
  SELECT 14, 'Consistency', 'Outbound OTD across source systems (TMS, CRM) vs. one governed answer',
         ROUND(s.spread * 100, 1) || ' pts spread across ' || s.sources || ' sources -> 0 pts governed', 'MEASURED',
         'V_SOURCE_DEFINITION_SPREAD' FROM src s
  UNION ALL
  SELECT 15, 'Accuracy', 'Cortex Analyst resolves answerable questions to the governed metric (run as each persona)',
         ROUND(100 * a.passed / NULLIF(a.questions, 0), 1) || '% (' || a.passed || ' / ' || a.questions || '), '
           || a.ungoverned_blocked || ' raw-table SQL blocked by the guard',
         'MEASURED', 'ANALYST_PARITY_RESULT (run ' || TO_VARCHAR(a.run_at, 'YYYY-MM-DD') || ')' FROM an a WHERE a.questions > 0
  UNION ALL
  SELECT 16, 'Accuracy', 'Invented-metric and out-of-scope questions not answered: Cortex Analyst path vs. registry engine',
         a.refusals_correct || ' / ' || a.refusals_expected || ' Analyst path (guard + persona scope) vs. ' || e.refusals_correct || ' / ' || e.refusals_expected
           || ' registry engine',
         'MEASURED', 'ANALYST_PARITY_RESULT + AGENT_EVAL_RUN' FROM an a, ev e WHERE a.refusals_expected > 0
)
ORDER BY ord;

GRANT SELECT ON VIEW V_IMPACT_SCORECARD TO ROLE SC_PLANNER;
GRANT SELECT ON VIEW V_IMPACT_SCORECARD TO ROLE SC_PROCUREMENT;
GRANT SELECT ON VIEW V_IMPACT_SCORECARD TO ROLE SC_LOGISTICS;
GRANT SELECT ON VIEW V_IMPACT_SCORECARD TO ROLE SC_LOGISTICS_EU;
GRANT SELECT ON VIEW V_IMPACT_SCORECARD TO ROLE SC_ONTOLOGY_STEWARD;

SELECT * FROM V_IMPACT_SCORECARD;
