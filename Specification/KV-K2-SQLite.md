# KV-K2 — SQLite storage profile

Project Editor's Draft, 2026-12-23. Experimental: neither the API nor the stored
format is a stable commitment. Extends [KV-K0](https://github.com/ThorFuchs/Swift-KV/blob/main/Specification/KV-K0.md) without changing key identity
or mutation semantics. Values are Swift-JSON 2 values. The database is Swift-SQLite
1.8 or later.

## S01 — Ownership

The application owns the database, its migrations and every transaction. The adapter
opens no connection, starts no transaction on its own and keeps no state between
operations. Its two transaction helpers commit when the closure returns and roll back on
every thrown error.

## S02 — Schema

One set of objects in `main` holds any number of maps:

| Object | Content |
| --- | --- |
| `swift_kv_entries` | `map BLOB`, `key BLOB`, `codec INTEGER`, `payload TEXT`; primary key `(map, key)` |
| `swift_kv_maps` | `map BLOB`, `entries INTEGER`; one row per nonempty map |
| two triggers | keep `entries` equal to the number of rows of the map |

Both tables are `STRICT, WITHOUT ROWID`. `KVSQLiteSchema.migration(version:)` creates
them at a position the application chooses. `verify(in:)` compares the stored definitions
byte for byte. Any change to them is a new schema version with its own migration.

## S03 — Identity

Keys and map identities are the exact UTF-8 bytes of a `KVKey`, stored as BLOB. SQLite
compares BLOBs bytewise, so equality and order match KV-K03 and KV-K04. A map is addressed by
its own column, never by a joined string.

## S04 — Values and presence

A payload is one strict JSON text in SQLite `TEXT`, written by Swift-JSON with members in
scalar order. JSON null is the text `null`. SQL NULL is refused by the table. A missing row
is `missing`.

Numbers are exact. A parsed number keeps its spelling. A number built in code is written
in Swift-JSON's normalized form, for example `1000`. Swift-JSON 1 wrote `1e3` instead, and
rows written with it keep that text. `1e3` and `1000` are the same JSON value, but SQLite's
JSON functions read `1e3` as REAL and `1000` as INTEGER. Payload bytes are therefore not a
canonical form, and equality is decided on decoded values.

`codec` is 1 for this profile. A row with another number fails with `unsupportedCodec`.

## S05 — Operations

`insert`, `replace`, `put`, `remove`, `lookup` and `contains` follow KV-M02, KV-M03 and
KV-L02, including the order of checks. An update changes the row in place. `replace`, `put`
and `remove` return the previous value and so must be able to read it. `discard` removes a row
without reading it.

A failed operation changes nothing. Earlier operations in the same transaction are only
undone if the transaction rolls back. An unknown commit outcome is reported and never retried.

## S06 — Limits

| Limit | Default |
| --- | --- |
| Entries per map | 100,000 (`KVLimits`) |
| Key | 4,096 bytes (`KVLimits`) |
| Payload | 1 MiB |
| Payload bytes of one `load` | 64 MiB |
| JSON structure | `JSONLimits.balanced` |

A row must also fit `hardMaxResultBytes` of the database, 16 MiB by default. The payload
limit is checked in SQL before the payload is copied. `load` reads pages in one snapshot
and returns the whole map or an error.

## S07 — Stored data the adapter didn't write

Stored payloads are parsed strictly; `CHECK` constraints and `json_valid` aren't relied on.
Malformed JSON, invalid key bytes, oversized rows, an unknown codec and a wrong count fail
with typed errors that contain no key or payload. Nothing is repaired or overwritten silently.

## S08 — Not covered

Observation, paging, ranges, prefixes, revisions, compare-and-swap, expiry, sync, and
durability after power loss. The adapter uses `octet_length`, which needs SQLite 3.43 or
newer. Apple platforms use the system SQLite; other platforms use the engine vendored by
Swift-SQLite.
