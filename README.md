# SyncLane

> Offline-first synchronization for Flutter. Keep your database. Keep your
> backend. Sync reliably.

SyncLane is a modular synchronization engine. It records local mutations as
durable operations and delivers them to an existing REST backend with leases,
retries, dependency ordering and explicit conflict handling. You keep your
current database, HTTP client and state management.

**Status:** stable (`1.0.0`). Delivery is at-least-once: your backend must
deduplicate on the idempotency key (see [synclane](packages/synclane)).

## Packages

| Package | Purpose | Status |
| --- | --- | --- |
| [`synclane`](packages/synclane) | Pure Dart core: operation model, state machine, queue, contracts | Stable |
| [`synclane_test`](packages/synclane_test) | In-memory storage, fake clock, ID generator, storage contract tests | Stable |
| [`synclane_drift`](packages/synclane_drift) | Drift persistence and transactional outbox | Stable |
| [`synclane_dio`](packages/synclane_dio) | Dio REST transport | Stable |
| [`synclane_flutter`](packages/synclane_flutter) | Lifecycle and connectivity triggers, sync status | Stable |
| [`synclane_inspector`](packages/synclane_inspector) | Developer diagnostics UI, redacted exports | Stable |
| [`synclane_e2e`](packages/synclane_e2e) | End-to-end tests against a real HTTP backend (not published) | Internal |

## Build plan

The full design is in the architecture blueprint. Each step ends with green
analysis and tests.

- [x] **Step 1: Core contracts.** Workspace, operation model, state machine,
  `SyncStorage`/`SyncTransport` contracts, in-memory queue, storage contract
  test suite.
- [x] **Step 2: Execution engine.** Retry policy with jitter, error
  classification, executor (lease → send → classify → persist), crash
  recovery, fake transport.
- [x] **Step 3: Drift adapter.** Tables, indexes, migrations, atomic leases,
  shared-transaction outbox; must pass the storage contract suite.
- [x] **Step 4: Dio adapter.** Request mapping, idempotency headers,
  `Retry-After`, auth hooks, status classification.
- [x] **Step 5: Entities and dependencies.** Entity registration, REST
  endpoint mapping, dependency gating, temporary-ID rewriting.
- [x] **Step 6: Conflicts and pull.** Conflict resolvers, cursor-based pull,
  checkpoints, tombstones.
- [x] **Step 7: Flutter integration.** Lifecycle, connectivity and retry triggers;
  listenable sync status.
- [x] **Step 8: Inspector.** Queue statistics, operation details, conflict
  inspection, event timeline, safe developer actions, redacted exports.

## Development

The core packages require Dart 3.6 or later; `synclane_flutter` and
`synclane_inspector` require Flutter 3.27 or later. This repository is a
[Pub workspace](https://dart.dev/tools/pub/workspaces).

```sh
flutter pub get                  # resolve the whole workspace (it contains a Flutter package)
dart analyze --fatal-infos       # static analysis
dart format .                    # format
(cd packages/synclane && dart test)
(cd packages/synclane_test && dart test)
(cd packages/synclane_drift && dart test)   # needs SQLite (libsqlite3-dev on Linux)
(cd packages/synclane_dio && dart test)
(cd packages/synclane_flutter && flutter test)
(cd packages/synclane_inspector && flutter test)
(cd packages/synclane_e2e && dart test)      # needs SQLite
```

## Releasing

Packages are published to pub.dev by the [Publish workflow](.github/workflows/publish.yml)
when a tag `<package>-v<version>` is pushed, for example `synclane_drift-v1.0.2`.
It checks that the tag matches the pubspec version, analyzes and tests the
package, then publishes it with a short-lived token from GitHub (no stored
secrets).

1. Bump `version` in the package's `pubspec.yaml` (and in dependents'
   constraints if needed), and add a `CHANGELOG.md` entry.
2. Merge to `main`.
3. Run `tool/release.sh` from an up-to-date `main`. It tags every package whose
   version isn't tagged yet, in dependency order, one at a time, and waits for
   each publish. `tool/release.sh synclane_drift` releases one package;
   `--dry-run` only lists the tags.

Push tags one at a time (the script does): GitHub starts no workflow when more
than three tags are pushed at once. To check a package without publishing,
run the workflow manually from the Actions tab.

## Documentation

- [Operation lifecycle and initial contracts](docs/architecture/operation-lifecycle.md)
- [Execution engine](docs/architecture/execution-engine.md)
- [Entities and dependencies](docs/architecture/entities-and-dependencies.md)
- [Conflicts and pull](docs/architecture/conflicts-and-pull.md)
- [Drift adapter and transactional outbox](packages/synclane_drift/README.md)
- [Dio transport](packages/synclane_dio/README.md)
- [Flutter integration](packages/synclane_flutter/README.md)
- [Inspector](packages/synclane_inspector/README.md)
- [Architecture decision records](docs/architecture/decisions/)

## License

MIT. See [LICENSE](LICENSE).
