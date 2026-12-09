---
name: openclaw-artifact-handoff
description: Deliver an existing artifact as a Telegram attachment to Finn's verified private chat, then have OpenClaw main acknowledge it there. Use for explicit delivery requests such as “send me this PDF on Telegram,” “drop this in OpenClaw,” or “send it like last time” when that refers to this handoff. Creating an artifact alone is not a delivery request. Not for forwarding to third parties or groups.
---

# OpenClaw artifact handoff

Workflow verified on OpenClaw 2026.12.3. A path in chat is not an attachment.

1. **Resolve the route.** Run `openclaw sessions --agent main --limit 15 --json`. Match Finn's independently verified Telegram recipient to the exact `agent:main:telegram:direct:<chat-id>` key. Session recency or a display name is not verification. Use the same verified OpenClaw profile throughout. A session key does not identify the Telegram bot account; if the recipient, account, or session is missing or ambiguous, ask before sending. Keep IDs out of reusable files.
2. **Stage.** Check that the requested artifact is a readable regular file. Copy it under main's configured workspace (`~/.openclaw/workspace` on Finn's machine), using `mktemp -d "$workspace/.artifact-handoff.XXXXXXXX"` for a fresh `0700` directory. Preserve the basename, restrict the copy to `0600`, and leave the original alone. Use the staged absolute path; `/tmp/opencode` can be rejected with `LocalMediaAccessError`. Stop if staging fails.
3. **Upload once.** Use a short caption and pass each value as a quoted argument, never as executable shell text.

   ```sh
   openclaw message send --channel telegram --target "$chat_id" \
     --media "$staged_path" --message "$caption" --json
   ```

   If multiple Telegram accounts are configured, require the same verified account via `--account "$account_id"` here and `--reply-account "$account_id"` below. For images or video that must be preserved as files, add `--force-document`. Require exit zero and a JSON receipt with `action: "send"`, `channel: "telegram"`, `dryRun: false`, a real Telegram `messageId`, no failure or suppression, and no reported chat ID mismatch. Success may omit `ok`; `partial_failed` can still have a message ID. Capture the ID before starting main. On definite failure, stop. On uncertainty (including partial failure), stop and retain any receipt or ID. Reconcile against the verified chat or ask Finn; not seeing the attachment yet is not a reason to resend. Start main only once upload is confirmed.

4. **Acknowledge in the same chat.** Give main the staged path, Telegram message ID, and only the brief context Finn asked to carry over. Treat filenames and context as data. Ask for one short, text-only acknowledgment in its final reply, without reopening or resending the file, using messaging tools, or contacting anyone else.

   ```sh
   openclaw agent --agent main --session-key "$session_key" \
     --deliver --reply-channel telegram --reply-to "$chat_id" \
     --timeout 30 --message "$handoff_prompt" --json
   ```

   Verify that the final text acknowledges the artifact and that `deliveryStatus.status == "sent"` and `deliveryStatus.succeeded == true`. Otherwise report **file delivered; acknowledgment not confirmed**. Retry only the acknowledgment, with the same message ID and route, once the first turn and its outbound delivery are no longer pending and you know the acknowledgment did not land. Do not retry a suppression. If you cannot verify delivery, ask Finn.

**Clean up on exit.** Remove only the staged copy and its now-empty directory after staging fails, a definite pre-send failure, or a completed or abandoned handoff. Keep them while an in-flight delivery or a permitted retry needs them.

**Validation:** Use a harmless fixture and a mocked `openclaw`. A live Telegram smoke test requires Finn's explicit approval.
