# Working on Swift-KV-SQLite

Read Specification/KV-K2-SQLite.md first. Update it together with code and tests.

- Keys are exact UTF-8 bytes. Never normalize, fold case or compare them as text.
- A present JSON null, an empty string and a missing key are different.
- The application owns the database, migrations and transactions. The adapter opens and
  migrates nothing on its own.
- Never repair or overwrite unreadable rows silently. Errors carry no key or payload.
- Any change to the stored schema or payload needs a new version and a migration.
- Dependencies are version ranges up to the next major version. `Package.resolved` names the
  tested versions. One graph must be able to hold this package and Swift-KV-JSON.
- Run Tools/qualify.py with Swift 6.4.2. Don't infer Apple results from Linux.
- No merge, tag or release without the owner.
