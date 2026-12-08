## 1.0.0

- **Stable release**, aligned with `synclane` 1.0.0.
- README: the lease duration is set through `SyncEngineConfig`.

## 0.7.0-dev.2

- Added an example delivering to a local HTTP server, with a token refresh after a 401.
- Repository and issue tracker links point to the renamed `synclane` repository.

## 0.7.0-dev.1

- Version aligned with `synclane` 0.7.0-dev.1.

## 0.6.0-dev.1

- Version aligned with `synclane` 0.6.0-dev.1.

## 0.5.0-dev.1

- Version aligned with `synclane` 0.5.0-dev.1.

## 0.4.0-dev.1

- Version aligned with `synclane` 0.4.0-dev.1.

## 0.3.0-dev.1

- Initial `DioSyncTransport`: request mapping, `Idempotency-Key` header,
  per-request timeouts, cancellation on `close`, response normalization
  (lower-case headers, JSON decoding, request ID and ETag extraction).
- `SyncAuthentication`: per-account tokens, single-flight refresh on 401 with
  one retry under the same idempotency key.
- Dio failures mapped to safe `SyncTransportException`s that never expose
  request headers.
