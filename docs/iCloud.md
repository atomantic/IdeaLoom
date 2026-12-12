# Private library sync prototype (#14)

Sync is opt-in, off by default and independent of the Obsidian folder. The local SQLite library remains usable offline. The migration validates the previous defaults before sync can read the store. A clean installation merges by stable ID. Drafts, history including completion dates, custom prompts, favorite prompt IDs and starred idea keys sync. Purchases, preferences, achievements, notifications and folder permissions stay on the device.

## Protocol

Use one private custom zone, IdeaLoomV1, with one IdeaItem record per list, custom prompt, favorite or star. The payload field is Bytes containing versioned-by-zone JSON. Stable IDs avoid duplicate imports. Star record names hash the key to keep idea text out of identifiers. The local checkpoint commits in the same SQLite transaction as imported rows. It stores the bound account fingerprint, change token and last seen content digests. Do not switch the binding silently, even after sign-out. A device reset forgets the binding only after clearing the local library.

Fetch on activation, after debounced writes and on explicit retry. Fetch all pages before applying anything. Reject malformed rows, physical deletions and a lost zone. Retry an expired token with a full read. Compare the base digest with each side. A single edit wins. Concurrent edits keep the server list and save a deterministic local draft copy. Simultaneous edits with the same ideas and completion state need only one copy. A delete beats an edit. Durable tombstones prevent a disconnected installation from recreating deleted IDs. After observing a deletion, an explicit favorite, star or custom prompt addition can reuse its key. Keep tombstones until a future protocol supports safe compaction.

Check the local revision inside the import transaction. Only committed changes reach the Markdown mirror, which independently checks for vault conflicts. Markdown imports affect existing lists only and count as local edits. An upload records the intended digests before sending, so if the connection fails after the server commits, the next pull can acknowledge it before processing newer local changes. Use [conditional saves](https://developer.apple.com/documentation/cloudkit/ckmodifyrecordsoperation/savepolicy) in bounded batches. On failure keep local data and retry from the last known server state. Turning sync off keeps both libraries. Clear All Data turns sync off and clears only this device.

## Signed acceptance plan

1. Follow [Apple’s CloudKit setup](https://developer.apple.com/documentation/cloudkit/enabling-cloudkit-in-your-app) for net.shadowpuppet.ideator with iCloud.net.shadowpuppet.ideator. Confirm the provisioning profile grants that container. Build the application with IDEALOOM_CLOUDKIT=YES on two physical devices using the development environment. Ordinary builds use the original entitlements. No push subscription or background mode is required.
2. Seed one device with legacy defaults using the migration fixture. Back up its library. Confirm no records before opt-in. Sync and restore a fresh second installation. Compare IDs, dates, history, prompts, favorites and stars. Relaunch and verify no duplicate rows.
3. Edit one list offline on both devices, delete another and separately change its vault file. Reconnect in both orders. Confirm one conflict draft, no resurrection, no destructive vault overwrite and no repeat writes after another sync.
4. Test quota exhaustion and interrupted networking during upload. Verify the status, edit offline, recover and retry. Sign out, sign in as a different user and confirm the new private database receives nothing. Return to the original account and retry.
5. Verify Clear All Data does not delete the remote copy. Verify a build without CloudKit continues to work offline. Review the development schema and privacy disclosures before deploying a production schema or enabling the flag for distribution.

The signed matrix is a release gate. Simulated clients test reconciliation and failure handling, but cannot validate Apple account isolation, provisioning or quota enforcement.
