#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DB_NAME="${PANORAMIC_PG_TEST_DB:-panoramic_pg_test_$$}"
CREATED_DB=0

cleanup() {
  if [[ "$CREATED_DB" -eq 1 ]]; then
    dropdb --if-exists "$DB_NAME" >/dev/null 2>&1 || true
  fi
}
trap cleanup EXIT

if [[ -z "${PANORAMIC_PG_TEST_URL:-}" ]]; then
  createdb "$DB_NAME"
  CREATED_DB=1
  PSQL=(psql -v ON_ERROR_STOP=1 -q "$DB_NAME")
else
  PSQL=(psql -v ON_ERROR_STOP=1 -q "$PANORAMIC_PG_TEST_URL")
fi

echo "==> Applying 001_schema.sql and 002_views.sql..."
"${PSQL[@]}" -f "$ROOT/sql/001_schema.sql"
"${PSQL[@]}" -f "$ROOT/sql/002_views.sql"

echo "==> Inserting valid operational + control journeys and gate stamps..."
"${PSQL[@]}" <<'SQL'
INSERT INTO panoramic.runs (run_id, journey_id, workflow_id, flow_id, cohort, service_name, status, started_at)
VALUES
  ('run-op-1', 'journey-1', 'media-publication', 'media-enrichment.v1', 'operational', 'media-pipeline', 'completed', '2026-12-22T17:00:00Z'),
  ('run-ctrl-1', 'journey-ctrl', 'media-publication', 'media-enrichment.v1', 'control', 'media-pipeline', 'completed', '2026-12-22T17:01:00Z');

INSERT INTO panoramic.observations (
  observation_id, observed_at, journey_id, run_id, workflow_id, flow_id, cohort,
  checkpoint_id, causal_seq, outcome, duration_ms, queue_wait_ms
)
VALUES
  ('obs-1', '2026-12-22T17:00:00Z', 'journey-1', 'run-op-1', 'media-publication', 'media-enrichment.v1', 'operational', 'ingest', 1, 'ok', 100.0, 5.0),
  ('obs-2', '2026-12-22T17:00:02Z', 'journey-1', 'run-op-1', 'media-publication', 'media-enrichment.v1', 'operational', 'enrich', 2, 'ok', 250.0, 10.0),
  ('obs-seq-late-clock-early-seq', '2026-12-22T17:00:05Z', 'journey-1', 'run-op-1', 'media-publication', 'media-enrichment.v1', 'operational', 'seq_3_by_causal', 3, 'ok', 15.0, 0.0),
  ('obs-seq-early-clock-late-seq', '2026-12-22T17:00:04Z', 'journey-1', 'run-op-1', 'media-publication', 'media-enrichment.v1', 'operational', 'seq_4_by_causal', 4, 'ok', 20.0, 0.0),
  ('obs-3', '2026-12-22T17:01:00Z', 'journey-ctrl', 'run-ctrl-1', 'media-publication', 'media-enrichment.v1', 'control', 'enrich', 1, 'ok', 9999.0, 0.0);

INSERT INTO panoramic.boundary_events (
  event_id, observed_at, run_id, journey_id, boundary_pair_id, boundary_role, surface, boundary_uri, trigger, actor_kind, outcome, interrupt_kind, exception_type
)
VALUES
  ('be-1', '2026-12-22T17:00:00Z', 'run-op-1', 'journey-1', 'pair-1', 'ingress', 'http', 'http://POST/operations/scan', 'manual', 'human', 'ok', NULL, NULL),
  ('be-2', '2026-12-22T17:00:01Z', 'run-op-1', 'journey-1', 'pair-1', 'egress', 'job', 'solid_queue://scan', 'manual', 'worker', 'ok', NULL, NULL),
  ('be-3', '2026-12-22T17:03:00Z', 'run-op-1', 'journey-1', 'pair-int-1', 'ingress', 'job', 'solid_queue://enrich', 'manual', 'worker', 'ok', NULL, NULL),
  ('be-4', '2026-12-22T17:03:01Z', 'run-op-1', 'journey-1', 'pair-int-1', 'interrupt', 'job', 'solid_queue://enrich', 'manual', 'worker', 'held', 'signal', 'ActiveJob::Interrupted'),
  ('be-5', '2026-12-22T17:04:00Z', 'run-op-1', 'journey-1', 'pair-open-1', 'ingress', 'http', 'http://POST/operations/orphan', 'manual', 'human', 'ok', NULL, NULL);

INSERT INTO panoramic.gate_stamps (work_item_id, gate_id, owner_role, stamped_at, source_kind, source_ref, run_id, duration_ms)
VALUES
  ('PR-1', 'plan_checked', 'architect', '2026-12-22T17:00:00Z', 'git_commit', 'abc123', 'run-op-1', 5000),
  ('PR-1', 'ci_green', 'ci', '2026-12-22T17:02:00Z', 'ci_run', '999', 'run-op-1', 30000);
SQL

echo "==> Verifying append-only triggers reject UPDATE and DELETE..."
if "${PSQL[@]}" -c "UPDATE panoramic.observations SET outcome = 'tampered' WHERE observation_id = 'obs-1';" 2>/dev/null; then
  echo "FAIL: observations UPDATE should have been rejected" >&2
  exit 1
fi
if "${PSQL[@]}" -c "DELETE FROM panoramic.boundary_events WHERE event_id = 'be-1';" 2>/dev/null; then
  echo "FAIL: boundary_events DELETE should have been rejected" >&2
  exit 1
fi
if "${PSQL[@]}" -c "DELETE FROM panoramic.gate_stamps WHERE work_item_id = 'PR-1';" 2>/dev/null; then
  echo "FAIL: gate_stamps DELETE should have been rejected" >&2
  exit 1
fi

echo "==> Verifying CHECK constraints reject invalid cohort..."
if "${PSQL[@]}" -c "INSERT INTO panoramic.runs (run_id, journey_id, workflow_id, flow_id, cohort, service_name) VALUES ('bad', 'j', 'w', 'f', 'synthetic', 's');" 2>/dev/null; then
  echo "FAIL: invalid cohort should have been rejected" >&2
  exit 1
fi

echo "==> Verifying analytical and cartography views..."
"${PSQL[@]}" -At <<'SQL'
DO $$
DECLARE
  op_p50 DOUBLE PRECISION;
  pair_closed BOOLEAN;
  missing_fk_idx INTEGER;
  waterfall_ms DOUBLE PRECISION;
  wait_ms DOUBLE PRECISION;
  open_cnt INTEGER;
  seq4_ms DOUBLE PRECISION;
BEGIN
  SELECT p50_duration_ms INTO op_p50
  FROM panoramic.v_cohort_calibration
  WHERE cohort = 'operational' AND checkpoint_id = 'enrich';
  IF op_p50 <> 250.0 THEN
    RAISE EXCEPTION 'Cohort isolation failed: expected op_p50=250.0, got %', op_p50;
  END IF;

  SELECT is_closed INTO pair_closed
  FROM panoramic.v_boundary_pairs WHERE boundary_pair_id = 'pair-1';
  IF NOT pair_closed THEN
    RAISE EXCEPTION 'Expected pair-1 to be closed';
  END IF;

  SELECT (is_closed AND has_interrupt AND NOT has_error) INTO pair_closed
  FROM panoramic.v_boundary_pairs WHERE boundary_pair_id = 'pair-int-1';
  IF NOT pair_closed THEN
    RAISE EXCEPTION 'Expected pair-int-1 to be closed on interrupt without has_error';
  END IF;

  SELECT elapsed_since_prev_ms INTO waterfall_ms
  FROM panoramic.v_run_waterfall WHERE observation_id = 'obs-2';
  IF waterfall_ms <> 2000.0 THEN
    RAISE EXCEPTION 'Expected elapsed_since_prev_ms=2000.0, got %', waterfall_ms;
  END IF;

  SELECT elapsed_since_prev_ms INTO seq4_ms
  FROM panoramic.v_run_waterfall WHERE observation_id = 'obs-seq-early-clock-late-seq';
  IF seq4_ms <> -1000.0 THEN
    RAISE EXCEPTION 'Expected causal_seq ordering to precede clock (-1000.0ms), got %', seq4_ms;
  END IF;

  SELECT COUNT(*) INTO open_cnt
  FROM panoramic.v_open_pairs;
  IF open_cnt <> 1 THEN
    RAISE EXCEPTION 'Expected exactly 1 open pair (pair-open-1), got %', open_cnt;
  END IF;

  SELECT inferred_wait_ms INTO wait_ms
  FROM panoramic.v_gates_and_waits WHERE gate_id = 'ci_green';
  IF wait_ms <> 90000.0 THEN
    RAISE EXCEPTION 'Expected inferred_wait_ms=90000.0, got %', wait_ms;
  END IF;

  SELECT COUNT(*) INTO missing_fk_idx
  FROM panoramic.v_cartography_fk_audit WHERE schema_name = 'panoramic';
  IF missing_fk_idx <> 0 THEN
    RAISE EXCEPTION 'Expected zero unindexed FKs in panoramic schema, found %', missing_fk_idx;
  END IF;
END;
$$;
SQL

echo "PASS: panoramic-pg schema, triggers, constraints, views, and FK index cartography verified."
