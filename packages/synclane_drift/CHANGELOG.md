## 1.2.0

- `DriftSyncStorage` implements `SyncStorageAccountPurge`, deleting an
  account's operations, conflicts, ID mappings and checkpoints in one
  transaction. In a shared database, call `SyncEngine.purgeAccount` inside
  `database.transaction` to delete your own rows in the same transaction. No
  schema change.

## 1.1.0

- `DriftSyncStorage` implements `SyncStorageCompaction`, deleting finished
  operations in one query. Schema version 5 adds an index on the operations'
  status and update time; existing databases are migrated on `initialize`.

## 1.0.1

- Accepts Drift 2.29 and 2.30 (`drift: ^2.29.0`, was `^2.31.0`). The test
  suite passes against Drift 2.29.0.

## 1.0.0

- **Stable release**, aligned with `synclane` 1.0.0.
- `DriftSyncStorage.resolveLocalId`. Schema version 4 adds an index on the
  server ID of ID mappings; existing databases are migrated on `initialize`.

## 0.7.0-dev.2

- Added an example of the transactional outbox, including a rolled-back write.
- Repository and issue tracker links point to the renamed `synclane` repository.

## 0.7.0-dev.1

- `listOperations` (`ORDER BY created_at DESC, seq DESC` with `LIMIT` and
  `OFFSET`).

## 0.6.0-dev.1

- `countOperations` (`GROUP BY status`).

## 0.5.0-dev.1

- Schema version 3: `synclane_conflicts` table.
- Conflict persistence methods.

## 0.4.0-dev.1

- Schema version 2: `synclane_id_mappings` table (migration tested with pending
  operations).
- `findDependentOperations` via `json_each`, `saveIdMapping`, `resolveServerId`.

## 0.3.0-dev.1

- Initial `DriftSyncStorage` (shared and separate database modes), passing the
  full storage contract suite.
- Independent, versioned `synclane_*` schema with indexed eligibility, entity
  and lease queries.
- Transactional outbox through Drift's zone-based transactions.
- `SyncLaneDatabase` for dedicated metadata databases.
