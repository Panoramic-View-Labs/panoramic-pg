# panoramic-pg

Namespaced PostgreSQL schema contract and analytical SQL views for **Panoramic View Labs** (schema-only—no cross-language ORM runtime).

## Schema (`panoramic.*`)

- [`sql/001_schema.sql`](sql/001_schema.sql) — `panoramic` schema, `runs`, `observations`, `boundary_events`, `correlations`, `gate_stamps`, `CHECK` enum contracts, indexed foreign keys, and `BEFORE UPDATE OR DELETE` immutability triggers (`panoramic.prevent_mutation()`).
- [`sql/002_views.sql`](sql/002_views.sql) — Orthogonal rotation views:
  - `panoramic.v_run_waterfall` — checkpoint execution and inter-marker timing per run
  - `panoramic.v_cohort_calibration` — cohort-isolated (`operational` vs `control`) empirical percentiles (`p50`/`p90`/`p95`/`p99`)
  - `panoramic.v_boundary_pairs` — open/closed circuit-seam pairing
  - `panoramic.v_gates_and_waits` — human/agent and machine gate waterfall with inferred grey wait
  - `panoramic.v_cartography_fk_audit` — `pg_catalog` check for foreign keys missing leading indexes

## Verification

```sh
make test
```
