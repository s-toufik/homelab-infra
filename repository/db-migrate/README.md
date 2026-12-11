# db-migrate: PostgreSQL migrations

Versioned SQL for the schemas the homelab owns (`tasker`, read and written by tasker-service; `notification`, by notification-service; `issues`, served by [PostgREST](../postgrest-issues/README.md); `kitchen`, by [kitchen-atelier](https://github.com/s-toufik/kitchen-atelier)), applied by [dbmate](https://github.com/amacneil/dbmate). The database itself, its roles and passwords are [repository/postgres](../postgres/README.md).

```text
repository/db-migrate/
├── values.yaml.gotmpl          the db-migrate release: every file below, applied by a dbmate job
└── migrations/
    ├── 001_create_roles.sql              tasker_web (no login), postgrest (login, no superuser, no RLS bypass)
    ├── 002_create_schema_and_tables.sql  tasker.workflows, tasker.block_favorites, owner column, JSON checks
    ├── 003_create_auth_functions.sql     tasker.current_username(), tasker.check_request()
    ├── 004_enable_rls.sql                row-level security, enforced, owner-only policies
    ├── 005_grant_permissions.sql         privileges; PUBLIC loses access to the schema and to public's CREATE
    ├── 006_create_kitchen_schema_and_ingredients.sql  kitchen_atelier (login, owns its schema directly), kitchen.ingredients (the CIQUAL catalog)
    ├── 007_create_issues_schema.sql      issues_web (no login), issues.reports, RLS: insert your own, admin triage left to Caddy
    ├── 008_grant_kitchen_ingredients.sql kitchen_atelier may read and write kitchen.ingredients and every later kitchen table
    ├── 009_add_ingredient_classification_and_nutrition.sql  CIQUAL groups, edition and full nutrition on kitchen.ingredients
    ├── 010_grant_issues_web_to_postgrest.sql  postgrest may act as issues_web
    ├── 011_create_kitchen_products.sql   kitchen.products: store products sold in France (Open Food Facts), trigram search on brand and name
    ├── 012_index_kitchen_products_by_popularity.sql  kitchen.products paged most scanned first, without a query
    ├── 013_hand_tasker_to_tasker_service.sql  tasker leaves PostgREST: row security, functions and tasker_web removed
    ├── 014_create_tasker_service_tables.sql   tasker_service (login); workflows get cards, description, state, version; favorite_cards; schedules, runs, run_steps, outbox
    └── 015_create_notification_schema.sql  notification_service (login), notification.notifications (also its delivery queue)
```

## How it runs

The `db-migrate` release holds the migration files in a ConfigMap and a job that runs `dbmate migrate` as the `postgres` superuser after every install and upgrade: only the migrations not applied yet, recorded in `public.schema_migrations`. A new or changed file changes the release, so `make apply` runs it; the services that use a schema are deployed after it.

Passwords are never in a migration: the PostgreSQL operator applies them to the roles from their Secrets.

## Commands

| To… | make | Raw command |
|---|---|---|
| Create the next migration file | `make migration-new NAME=add_workflow_tags` | create `migrations/<next number>_add_workflow_tags.sql` with `-- migrate:up` and `-- migrate:down` |
| Apply pending migrations | `make migrate` | `helmfile -l name=db-migrate sync`, then `NOTIFY pgrst, 'reload schema'` in psql |
| See applied and pending | `make migrate-status` | `./scripts/dbmate.sh status` |
| Undo the latest | `make migrate-rollback` | `./scripts/dbmate.sh rollback` |

Rules: never edit a migration that has run (add a new one); always write the `migrate:down`; end a migration that changes what PostgREST exposes with `NOTIFY pgrst, 'reload schema';`. `make validate` checks every file has both sections; `make verify` reports any migration still pending.

The step-by-step version is in [`devops_guide.md`](../../devops_guide.md#database-migrations).
