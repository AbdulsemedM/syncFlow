## 1.2.0

- `InMemorySyncStorage` implements `SyncStorageAccountPurge`.
- `InMemoryEntityAdapter.fullResyncAccounts` and
  `completedFullResyncAccounts` record the account of each full resync.
- The storage contract suite tests `purgeAccount` for storages that implement
  it: every status, conflicts, ID mappings and checkpoints of one account and
  nothing of the others, a purged in-flight operation cannot be written back,
  and the purge joins an enclosing transaction.

## 1.1.0

- `InMemorySyncStorage` implements `SyncStorageCompaction`.
- The storage contract suite tests `deleteFinishedOperations` for storages
  that implement it.

## 1.0.0

- **Stable release**, aligned with `synclane` 1.0.0.
- `InMemorySyncStorage.resolveLocalId`, with a contract test.
- `InMemoryEntityAdapter` extends `SyncEntityAdapter` and records
  acknowledgements and completed full resyncs.

## 0.7.0-dev.2

- Added an example: a retried delivery deduplicated by idempotency key, and the storage contract suite.
- Repository and issue tracker links point to the renamed `synclane` repository.

## 0.7.0-dev.1

- `listOperations` in `InMemorySyncStorage` and the contract suite.

## 0.6.0-dev.1

- `countOperations` in `InMemorySyncStorage` and the contract suite.

## 0.5.0-dev.1

- `InMemoryEntityAdapter` for pull and conflict tests.
- Conflict storage in `InMemorySyncStorage` and the contract suite.

## 0.4.0-dev.1

- In-memory and contract-test support for dependent lookup and ID mappings.

## 0.3.0-dev.1

- `InMemorySyncStorage.runInTransaction` with savepoint rollback; all calls
  are serialized like a database's writers.
- Transaction contract tests: commit, rollback, nested savepoints, isolation
  from outside readers.

## 0.2.0-dev.1

- `FakeSyncTransport`: scriptable transport that records requests.
- `FakeIdempotentServer`: fake backend that deduplicates by idempotency key.
- `InMemorySyncStorage.findLatestActiveOperation` and matching contract tests.

## 0.1.0-dev.1

- `InMemorySyncStorage`, `FakeClock`, `SequentialIdGenerator`,
  `buildTestOperation`.
- `runSyncStorageContractTests` storage contract suite.
