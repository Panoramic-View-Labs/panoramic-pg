# panoramic-pg

PostgreSQL schema contract and analytical SQL views for **Panoramic View Labs** (schema-only—no cross-language ORM runtime).

## Scope

- **Append-only DDL**: Versioned SQL tables (`panoramic_runs`, `panoramic_boundary_events`, `panoramic_observations`, `panoramic_correlations`, `panoramic_gate_stamps`) enforced by `BEFORE UPDATE OR DELETE` PostgreSQL triggers.
- **Role separation**: Least-privilege `rw` vs. read-only `ro` grants.
- **Analytical views**: Window-function `Gates and Waits` waterfall views (execution vs. queue wait vs. handoff latency) and `percentile_cont` cohort-isolated calibration views.
- **Schema cartography**: Read-only `pg_catalog` / `information_schema` audit queries for missing FK indexes and constraint drift.
