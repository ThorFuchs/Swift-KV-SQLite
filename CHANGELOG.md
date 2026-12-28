# Changelog

Until 1.0, a new minor version (0.2.0) can change the API and the stored format. Patch versions (0.1.1) don't.

## 0.1.0

The first tagged version.

- `KVSQLiteMap` stores a Swift-KV map with Swift-JSON values in a SQLite database that the
  application owns. Map changes and the application's own rows commit or roll back together.
- `KVSQLiteSchema.migration(version:)` adds the tables to the application's migrations, and
  `verify(in:)` checks them.
- `kvWrite` and `kvRead` run one transaction with typed errors. Unreadable rows are reported and
  never overwritten.
- Requires Swift-SQLite 1.9.1 or later, which fixes a connection that could stay inside a
  transaction after a cancelled write.
- Works with Swift-KV from 0.1.0 and Swift-JSON from 2.0.0.
