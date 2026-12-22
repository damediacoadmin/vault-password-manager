# Shared vaults (design only, December 2026)

Status: **design only. Nothing here is built.** This describes how Vault could let a family or a small
team share some logins, without the sync server ever being able to read them, and without weakening the
personal vault that exists today.

## Goals

- A person can create a **shared vault** ("Family", "Office") next to their personal vault and invite
  other Vault users to it.
- Every member's devices can read and edit the shared items. Nobody else can, including whoever runs
  the sync server.
- Inviting someone needs no typing of secrets: one QR code and a short number to compare, the same
  pattern people already use to link a Mac or a browser.
- Removing a member stops them from reading anything added or changed afterwards.
- The personal vault is untouched: its key, master password, recovery code and sync stay exactly as
  they are. A shared vault is an extra, separate thing.

Out of scope for the first version: permissions finer than "member" and "owner" (for example read-only
members), sharing a single item without a shared vault, and sharing with people who do not use Vault.

## Keys

Today each person has one **vault key** (a random 256-bit AES key), sealed on the device by the master
password, the recovery code and Face ID or Touch ID. Shared vaults add two kinds of key.

1. **Member identity key.** Each person gets one long-lived P-256 key-agreement key pair, made on their
   first device when they first use sharing. The private key is stored *inside their personal vault*
   (so it syncs to their own devices and is protected by everything that already protects the vault).
   The public key is their sharing identity. Its fingerprint (a hash of the public key) is what
   invitations bind to.

2. **Shared vault key.** Each shared vault has its own random 256-bit AES key, with a **key epoch**
   number that starts at 1. Items in the shared vault are sealed with it, exactly like the personal
   vault is sealed with the personal key (AES-GCM, with the vault id and epoch in the authenticated
   data so a sealed copy cannot be replayed into another vault or an older epoch).

The shared vault key is never stored or sent in the clear. For each member, it is **wrapped to that
member's identity public key**:

- the owner's device makes a one-time P-256 key pair, does ECDH with the member's identity public key,
  runs HKDF-SHA256 with the info string `vault-share-wrap-v1|<vault id>|<epoch>|<member fingerprint>`,
  and seals the shared vault key with AES-GCM;
- the wrap record is `{ member fingerprint, epoch, one-time public key, sealed key }`.

This is the same ECDH + HKDF + AES-GCM construction the device link and the Face ID wrap already use,
so no new cryptography is introduced.

Each member's device opens its wrap with the identity private key from its own personal vault, and
keeps the shared vault key in memory only while the personal vault is unlocked. Locking the personal
vault locks every shared vault too.

## What the server stores

A shared vault is a new kind of box on the same sync worker, with its own id:

- the sealed shared vault (ciphertext only, same size limits and version checks as a personal box);
- the member list: for each member, the identity **public** key, a display name chosen by the owner
  (sealed with the shared vault key, so the server does not learn names), the role (owner or member)
  and their current wrap;
- the current epoch number;
- a write token per member (only its hash is stored, as today), so the server can refuse writes from
  removed members.

The server never receives a vault key, a password, an item, a name in the clear, or an identity private
key. It cannot add a member on its own: a wrap is only useful if it was made by someone who holds the
shared vault key, and devices check every member-list change (see below).

## Inviting someone (QR with number match)

The invite reuses the link protocol (`Shared/DeviceLink.swift`), with the roles adjusted:

1. The **new member** opens Vault, goes to Settings, Shared vaults, Join with QR code. Their device shows
   a QR code: a random channel, their identity public key and their name.
2. The **owner** scans it in the shared vault's Members screen. The owner's device makes a nonce and a
   commitment, as in device linking, and the two devices exchange messages over a one-time link channel
   on the sync server (written once, read once, gone after 10 minutes).
3. Both screens show the same **6-digit match number**, computed from the channel, both public keys and
   both nonces. Because each side commits to its part before seeing the other's, a server or network in
   the middle cannot make the numbers agree. The owner and the new member compare the numbers in person
   or on a phone call, and both tap They Match. The owner also confirms with Face ID or Touch ID.
4. The owner's device wraps the shared vault key to the new member's identity public key, adds the
   member to the list, signs the change (below) and uploads it. The new member's device fetches the
   shared vault and its wrap, opens it, and shows the shared items.

If the two people are not together, they can still compare the number over a call. Vault never offers a
link or code that can be forwarded without the number check, because that is exactly where an attacker
would substitute their own key.

## Who changed the member list

Every member-list change (add, remove, role change, epoch change) is a small record sealed with the
shared vault key and also **signed** by the identity key of the person who made it (a P-256 signing key
derived alongside the key-agreement key and stored with it). Each device keeps the last member list it
accepted and only accepts a new one when:

- the epoch is the same or higher, never lower (no rollback to a list that still includes a removed
  member);
- the change is signed by a current owner;
- for removals, the epoch went up by exactly one and every remaining member has a new wrap.

Devices show a banner when someone joins or leaves ("Ana joined Family", "Sam was removed"), so a
surprise change is noticed.

## Removing a member (with key rotation)

Removing a member must stop them from reading anything new. Deleting their wrap is not enough, because
they may have kept the old shared vault key. So removal is always a **rotation**:

1. The owner chooses Remove on the member. Face ID or Touch ID confirms.
2. The owner's device makes a **new** shared vault key, raises the epoch by one, re-seals the whole shared
   vault with the new key, wraps the new key to each **remaining** member, and signs the new member list.
3. It uploads all of that in one write. The server deletes the removed member's write token, so their
   devices can no longer upload, and drops their old wrap.
4. Remaining members' devices see the new epoch, open their new wrap and carry on.

What the removed person keeps: anything they already saw or copied before removal, including the old
encrypted copy if they saved it. That cannot be taken back by any system; the app says so plainly
("Sam keeps anything already on their devices. Change the passwords that matter."). The Members screen
offers to list the logins that Sam could see, so they can be changed.

If the owner's device is offline when removing, the removal waits and the Members screen shows it as
pending. A member cannot remove the owner.

## Threat model

| Who | What they can do | What they cannot do |
| --- | --- | --- |
| Whoever runs or breaks into the sync server | See box ids, sizes, timing, how many members a shared vault has, and when it changes. Delete or withhold data (denial of service). Try to serve an old copy. | Read any item, name or key. Add a member (no shared key to wrap). Roll back the member list or the vault without devices noticing (epoch and version checks). |
| Someone on the network during an invite | Watch the QR exchange, try to swap keys. | Make the 6-digit numbers match (commitment scheme); if they swap keys, the numbers differ and the people stop. |
| A removed member | Keep what they already saw. Read old encrypted copies with the old key. | Read anything added or changed after removal (new key). Upload changes (token deleted). Re-add themselves (needs an owner's signature). |
| A current member who turns hostile | Read and change shared items, copy them out. Delete shared items (they go to the shared Trash first, and other members' devices keep the previous copy). | Read any other vault of the owner or other members. Change the member list (owner signature). |
| A thief with a locked device | Nothing more than today: shared vault keys live only in memory while the personal vault is unlocked. | Open any shared vault without the master password, Face ID or Touch ID, or the recovery code. |
| Someone who learns the server's sign-up code | Create empty boxes. | Join an existing shared vault. |

Residual risks to state in the app and docs: a member can always leak what they can see; comparing the
number is the user's job (Vault cannot do it for them); metadata (sizes, timing, member counts) is visible
to the server.

## Migration and rollout

- **No change for people who do not share.** The personal vault format, envelope and sync stay as they
  are. The identity key is created only the first time someone opens Shared vaults.
- **Version gate.** Shared vaults need every member's devices on the version that understands them. A
  device on an older build simply does not see shared vaults (they are separate boxes), so nothing breaks;
  the invite screen asks the person to update first.
- **Server.** The worker gains the shared-box routes and the member table; existing routes and personal
  boxes are untouched, so older builds keep syncing. Deploy the worker first, then the apps.
- **Backups.** An encrypted backup includes the identity private key (inside the personal vault). Shared
  vaults are not inside a personal backup; the Members screen tells the owner to keep their own backup of
  the shared vault (an owner-only export, sealed with the owner's personal key).
- **Erasing a device.** Erase on this device removes the shared vault copies and the identity key from
  this device only. Leaving a shared vault is a separate, explicit action.
- **Recovery.** If someone loses every device and recovers their personal vault with the recovery code,
  their identity key comes back with it, so their shared vaults come back too. If they lose the recovery
  code as well, an owner can re-invite them with a fresh identity.

## Work, in order (when this is approved)

1. Identity key in the personal vault, and its fingerprint in Settings.
2. Worker: shared-box routes, member table, per-member tokens, epoch checks; tests mirroring the
   personal-box tests plus rollback and removed-member tests.
3. Shared vault store on the devices: separate file, same sealing, merged list in the UI with a vault
   badge on each item.
4. Invite flow (reuse of the link protocol), Members screen, removal with rotation.
5. End-to-end tests with three throwaway identities (owner, member, removed member), including a
   removed member who keeps the old key and must not read a new item.
6. Security review of the whole feature before any release.
