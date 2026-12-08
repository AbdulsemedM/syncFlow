# synclane_e2e

End-to-end tests for SyncLane. Not published.

They run the Drift storage (in shared mode, with a SQLite file that survives
restarts) and the Dio transport against a real HTTP backend that deduplicates
by idempotency key, checks `If-Match` versions, assigns server IDs and serves a
changes feed. The backend can go down, drop a response after processing it,
hang, expire cursors or reject tokens.

```sh
dart test   # needs SQLite (libsqlite3-dev on Linux)
```
