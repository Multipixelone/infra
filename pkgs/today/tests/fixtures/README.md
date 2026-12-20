# CommuteCompass Today v1 fixtures

These synthetic JSON response bodies are shared contract-test data, not planner inputs or live captures. `valid/` contains schema- and semantically valid responses; the same file may be fresh for one case and expired for another. `invalid/` contains well-formed JSON that fails schema or semantic validation. There is no pre-existing shared wire suite; the `guards` entries name the gaps these vectors cover and the defect each is meant to catch.

[`cases.json`](cases.json) is a JSON array. For each element:

| Key | Meaning |
| --- | --- |
| `id` | Unique case identifier for diagnostics. |
| `file` | Response JSON path relative to this directory. Use the body as written, without normalizing timestamps or filling in missing evidence. |
| `now` | Frozen UTC read clock for validation and display. Do not use the current wall clock, file timestamp or receipt time. |
| `expect.schema_valid` | Boolean result of Draft 2020-12 schema validation **with date-time format checks enabled**. |
| `expect.semantic_valid` | Boolean result of schema **and** relationship validation, including no future observations. Use `false` after schema rejection without running relational checks. Expiration alone does not change validity. |
| `expect.freshness` | Root envelope result: `invalid` after validation failure, `expired` at or after root expiry, otherwise `fresh`. A fresh root can contain unavailable or expired branches. |
| `expect.compact` | Exact compact text, excluding a terminal newline. The empty string means no output. |
| `expect.phone`, `expect.playback` | Optional effective state enums after expiry handling and any plan dependency. Omitted means no assertion. `unknown` means no usable evidence for that branch, not idle, and does not require rewriting the raw JSON. |
| `guards` | Human-readable regression rationale, not an assertion or diagnostic string to match. |

Validate the schema before semantics; then apply root and branch read-time freshness and compare the requested display/effective states. These vectors cover the wire response and its deterministic interpretation. They do not establish source completeness, alarm provenance or audibility, HTTP/socket behavior, concurrent publishing, or terminal and phone integration. Test those in the owning workstreams.
