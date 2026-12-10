# Entities and dependencies

Step 5 adds entity registration, REST request mapping, failure propagation
between dependent operations, and temporary-ID rewriting.

## Registering entities

```dart
final entities = SyncEntityRegistry([
  SyncEntity(
    name: 'customers',
    endpoint: const RestEndpoint.crud('/customers'),
  ),
  SyncEntity(
    name: 'accounts',
    endpoint: const RestEndpoint.crud('/accounts'),
    references: {'customerId': 'customers'},
  ),
]);

final builder = RestRequestBuilder(entities: entities, storage: storage);

final engine = SyncEngine(
  storage: storage,
  transport: transport,
  requestBuilder: builder.build,
  entities: entities,
  activeAccount: () => auth.currentAccountId,
);
```

`RestEndpoint.crud('/customers')` maps operations to requests as follows:

| Operation | Request | Body |
| --- | --- | --- |
| create | `POST /customers` | payload |
| update | `PATCH /customers/{id}` | payload |
| delete | `DELETE /customers/{id}` | none |

- `{id}` is URL-encoded.
- A `null` path means that operation type is unsupported for the entity.
- A non-null `baseVersion` is sent as `If-Match`.
- `SyncEntity.requestBuilder` replaces the mapping entirely for endpoints that
  don't follow REST conventions.

A misconfigured operation, such as one for an unknown entity or with no
endpoint for its type, is rejected with category `serialization`. Nothing is
sent.

## Dependencies

An operation depends on:

- its explicit `dependencies`;
- (by default) the previous unfinished operation for the same entity, under
  its local or server ID;
- the unfinished create of every entity its `references` fields point to,
  if that create was queued before it. An order referencing `tmp-c1` waits
  until the customer `tmp-c1` exists on the server.

Before sending an operation, the engine checks each dependency:

| Dependency state | Effect on the dependent |
| --- | --- |
| `acknowledged` | satisfied |
| `cancelled` | satisfied: discarded work no longer blocks anything |
| missing | satisfied: finished operations are deleted after their retention period |
| `rejected` | **the dependent is rejected** with category `dependency`, without being sent |
| anything else | waiting: counted as `blocked` in the run result |

Rejection cascades. If creating a customer fails validation, the account
created for it and the transaction on that account are rejected in the same
run, each pointing at its prerequisite in `lastError`.

### Retrying after a correction

```dart
await queue.retry(customerCreateId); // also re-queues dependents
```

`retry` moves a rejected operation back to `pending` and resets its attempts
and error, keeping its ID and idempotency key. By default it also re-queues,
recursively, every operation that was rejected **because of it** (category
`dependency`). Dependents rejected for their own reasons are left alone. It all
happens in one storage transaction.

## Temporary IDs

Offline-created entities get a local ID, such as `tmp-c1`. When the server
acknowledges the create with a different ID, the engine reads it with
`SyncEntity.serverIdFrom` (default: `id` in a JSON body) and stores a
`SyncIdMapping` **in the same transaction as the acknowledgement**. A crash
can never leave an acknowledged create whose dependents would still be sent to
the temporary ID.

From then on, `RestRequestBuilder` resolves IDs when it builds each request:

- `{id}` in paths: `PATCH /customers/tmp-c1` is sent as `PATCH /customers/srv-100`.
- Fields declared in `references` (a string or a list of strings):
  `{"customerId": "tmp-c1"}` is sent as `{"customerId": "srv-100"}`.

Stored operations are not rewritten. Resolution happens at send time, so it
also covers operations queued after the acknowledgement.

### Updating your rows

The entity's adapter receives a `SyncAcknowledgement` in
`applyAcknowledgement`, **in the same transaction as the acknowledgement**:

- `serverId`: the server's ID, for the create and for later operations queued
  under the same local ID. Re-key your row from `localId`, replacing any row a
  pull already stored under the server ID (the create's response may have been
  lost while the pull saw the new entity).
- `serverVersion`: the entity's version after the operation (`ETag`, or
  `version` in the body). Store it and send it as the next mutation's
  `baseVersion`.
- `data`: the response body, if it is a JSON object.
- `accountId` (the operation's): which account the row belongs to, when one
  device holds several.

If the adapter throws, the acknowledgement is rolled back and the operation is
delivered again later with the same idempotency key.

After re-keying, enqueue under either ID. SyncLane treats the local and server
IDs of one entity as one entity, so operations stay in order and pulls see
pending local changes under both. The engine also emits
`EntityIdAssigned(entityName, localId, serverId)` once the mapping is stored.

### Consecutive edits

When an operation is acknowledged with a version, the unfinished operations
queued after it for the same entity move to that version, instead of
conflicting with their own predecessor:

- after a conditional write, those based on the version it started from;
- after an unconditional write, every conditional one (the write has already
  replaced the server's state).

Operations without a base version stay unconditional. A change made on the
server by someone else in between is still detected as a conflict.

## Storage contract additions

| Method | Purpose |
| --- | --- |
| `findDependentOperations(id)` | Operations listing `id` as a dependency, in queue order (exact element match) |
| `saveIdMapping(mapping)` | Upserts a local-to-server ID mapping |
| `resolveServerId(account, entity, localId)` | Looks up a mapping |

The Drift adapter stores mappings in `synclane_id_mappings` (schema version 2)
and finds dependents with SQLite's `json_each`.
