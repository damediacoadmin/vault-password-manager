# Sync merge: field-level merge and item-level storage (design, December 2026)

Status: the field-level merge is built and unit-tested (`Shared/FieldMerge.swift`,
`Tests/FieldMergeTests.swift`) but is **not yet used by sync, and stays off** until the switch-on plan
below is followed. Item-level storage is a design only.
Nothing here has shipped to a device.

## Today

Each device uploads the whole sealed vault. When two devices changed the vault, `Sync.merge` keeps the
newer copy of each whole item. An edit to the password on one device and to the notes on another,
both offline, loses one of them (the older one).

## Field-level merge

1. After every successful sync, each device keeps a **fingerprint** of each item as synced: one
   12-byte HMAC per part of the item (title, username, password, websites, 2FA key, notes, fields,
   collection, tags, favorite, Claude switch, passkeys, files, trash state). The HMAC key comes from
   the vault key through HKDF ("vault-field-merge-v1"), so the fingerprint shows nothing about the
   values, not even a four-digit PIN, and is different for every vault.
2. On merge, for each part: if one side still matches the fingerprint, that side did not change it,
   so the other side's value is kept. If both changed it, the newer item wins that part (as today).
3. Password, change date and history move together. When both sides set a new password, the one that
   lost goes into history, so no password is ever dropped silently.
4. No fingerprint (a new item, or a device that has not synced since the change) means the newer
   item wins, which is exactly today's behaviour. That makes the change safe to roll out: old and new
   builds can sync with each other.

### Where the fingerprint lives

On each device only, in a file next to the vault in the app's own container (iOS: complete file
protection; Mac: the app container). About 200 bytes per item (14 parts × 12 bytes plus keys), so
about 1 MB for 5,000 items. It is never uploaded. It is rebuilt from the merged vault after each sync
and deleted by Erase.

### Migration

None needed on the server. The first sync after the update writes the first fingerprint; merges
before that behave as today. Rolling back to an older build simply stops using the file.

### Wiring (not done yet)

- `Sync.merge(a, b)` gains `base: FieldMerge.Fingerprint?` and calls `FieldMerge.merge` per item id
  present on both sides.
- `Sync.syncNow` saves `FieldMerge.fingerprint(merged.items, key:)` after a successful push.
- `VaultStore.eraseEverything` deletes the file.
- Tests to add at that point: two simulated devices editing different parts offline, then syncing in
  both orders against the local worker (extend `DeviceLinkTests`).

## Switching it on (plan, December 2026)

Field-level merge stays **off** until every step below is done. It is a change to how two copies of the
vault are combined, so a mistake could quietly keep the wrong value of a field on every device. The plan
is built so that each step can be undone and nothing is lost if it goes wrong.

### Before switching on

1. **Wire it behind a switch that is off.** Do the wiring listed above, but only call `FieldMerge.merge`
   when a per-device setting `syncFieldMerge` is on. Default off. With it off, sync behaves exactly as
   today and the fingerprint file is neither written nor read. Ship that build to every device first.
2. **Every device is updated.** Each device already reports itself in the synced device list
   (name and last seen). Add its app build number to that record in the same build as step 1. Settings,
   Sync, Connected devices then shows each device's build. Do not continue until every device listed has
   been seen on that build or newer in the last 7 days, and remove any device that will never be updated.
   (Old builds would still merge safely, because they only see the newer whole item, but an old device
   can undo a field-level merge by uploading its own whole copy, which is confusing to debug.)
3. **A backup exists.** On the device that will be switched on first, make an encrypted backup
   (Settings, Backup and export, Back up vault) and check it opens (Restore from backup, then Cancel at the last
   step). Note the item count shown. Keep that file until the end of the rollout.
4. **Tests pass on that build**: the unit tests in `Tests/FieldMergeTests.swift`, the two-device offline
   edit tests described under "Wiring", and `scripts/test-all.sh`.

### Switching on, one device at a time

5. Turn `syncFieldMerge` on for **one** device (a hidden toggle in Settings, Sync, Advanced, or a
   TestFlight build with it on). Use it for at least a week. After each sync, compare the item count with
   the other devices. Edit the same login on two devices while one is offline (one changes the password,
   the other the notes) and check both edits survive.
6. Turn it on for the remaining devices. Only then make it the default for new installs, in a later build.

### Rolling back

- **Quick rollback (any time):** turn `syncFieldMerge` off on every device. The next sync goes back to
  keeping the newer whole item, as today. Delete the fingerprint file (the same build removes it when the
  switch goes off). No server change, no data migration: the server never knew about the switch.
- **If a value looks wrong after a merge:** the losing password of any conflict is in that login's
  password history, so open the login, check Password History, and copy the right one back. Other fields have no
  history, so use the backup for those: open it on a spare test device, or restore it on the device
  (Restore replaces the vault on that device; it then syncs to the others as the newest copy).
- **If something is badly wrong:** turn sync off on every device but one, restore the backup on that
  one, then turn sync back on and let the others join again from Settings, Sync, Join.
- **Rolling back the app** to a build without field merge is also safe: older builds ignore the
  fingerprint file, as noted under Migration.

## Item-level storage on the server (design only)

Today every change uploads the whole sealed vault (one row, up to 6 MiB). With thousands of items this
costs bandwidth and makes two devices conflict more often.

Proposal: keep one small sealed **index** row (item ids, each item's version and a sealed hash) and one
sealed row per item. A change uploads the index and the changed items only, with the same
compare-and-swap on the index version that the whole-vault row uses now. Each item stays sealed with
the vault key, so the server learns only how many items there are and when each one changes. That
is more than today (today it learns only the total size and when anything changed), which is the main
privacy cost to weigh before building it. Padding item sizes to fixed buckets would limit what sizes
reveal.

Migration would be server-side additive (new routes beside the current one) with a one-time upload
per vault, and old builds would keep using the whole-vault row until every device is updated. Because
of the privacy trade and the size of the change, I recommend shipping field-level merge first and
deciding on item-level storage only if 5,000-item vaults prove slow in practice (see the speed test).
