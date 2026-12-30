# Link notebook delivery

Link's `commonplace.notebook.enable` defaults to `true`. The two identifiers
are opaque 32-character lowercase hex strings, not credentials or paths.
Neither is generated on boot. The [gateway](../modules/link/commonplace-private-api.nix)
keeps its existing pairing registry and schedule access.

| Configuration                       | Effect                                                                     |
| ----------------------------------- | -------------------------------------------------------------------------- |
| Neither ID set                      | No notebook authority or writer.                                           |
| `destination` only                  | Prepare accounts and state. Enable local notebook authority and discovery. |
| `destination` and `ledgerId`        | Connect the gateway and start the publisher if enabled.                    |
| `enable = false` with a destination | Retain authority for inspection without a writer.                          |

## Before enabling writes

These are prerequisites, not evidence of deployment. In Commonplace, see
`contracts/private-api/v1/notebook.md` for the exact commands and limits.

1. Verify the runtime checkout on Link, the destination and the existing
   installation. Initialize gateway authority once, preserving the registry
   and witness together. Do not re-pair. Initialization grants nothing.
2. Verify the publisher can read and search **every ancestor** of the desktop
   vault and checkout, including the home directory. The Linux path walker
   opens directories for reading. The publisher must read the source, list
   `Writing/`, read all Markdown there and create in `Writing/` and
   `Attachments/Notebook/`. Desktop group membership alone is insufficient.
   No automatic vault permission changes are intended.
3. Keep `/home/.commonplace-link/{intake,output}` private to the publisher,
   outside Sync on the vault filesystem. Output must share the vault mount.
   Check birth times, user xattrs and no-replace rename. Initialize a fresh
   ledger only once. Retain its ID separately. Bind offline as the publisher
   with the same mount namespace and desktop group ID used for serving.
   Binding is irreversible. Configure `ledgerId` only after binding.
4. Verify gateway authority before publisher startup. Keep both peer-checked
   sockets local. Check decision history and service isolation before a grant.
5. A specific installation grant and separate tablet consent are required.
   Editable history includes erased and undone strokes. Only a matching
   published receipt confirms delivery to Link, not Sync or backup.

## Pause and recovery

Stop the publisher for a pause. Withdrawal prevents new decisions, not work
already authorized. Regrant and transfer lack reconciliation. For rollback,
stop submissions, collect final statuses before withdrawal where possible,
then stop the publisher and retain the destination with `enable = false`.
Preserve both state directories, receipts, registry, witness and vault output.
Drain before structural maintenance. A reboot, remount or new mount namespace
can invalidate binding. No supported rebind or coordinated restore is established;
stop for review rather than reinitializing or clearing blockers.

## Acceptance still open

Commonplace `publish-native-notebook-to-vault` tasks 3.9a–b specify a disposable
trial. That trial was declined; an alternative live acceptance plan is not
approved. Verify trusted private TLS, isolation, saturation, redaction and
restart before rollout. nginx idle guards do not enforce the absolute 5-second
read and 10-second proxy deadlines. Neither admission under slow headers nor
absence of disk spill has been demonstrated on Link.
