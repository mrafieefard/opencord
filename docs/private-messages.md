# Private messages, friends and offline delivery

This document explains how Opencord implements end-to-end encrypted private messaging, friends, and offline message buffering, for both users and server administrators.

The desktop app and the phone app (docs/mobile.md → "Private messages") run the same core, so the encryption, the keys and words, relaying, offline delivery and the server's rules below are the same on both; where the screens differ, the text names the phone. Where this document says "app" it means either; a phone and a desktop with one identity are two devices of it.

## Overview and architecture

Opencord has no central server. Private messages and friend requests travel through shared servers where both participants are members. Servers act solely as untrusted relays and offline message mailboxes: they route encrypted payloads and store them only until the recipient's devices fetch and acknowledge them.

```
Device A ────(encrypted with Olm)────► Shared Server ────(encrypted with Olm)────► Device B
(Alice)                                (Relay)                                     (Bob)
```

## Encryption and security

### End-to-end encryption with Olm

All message bodies, edits, deletions, relay move notifications, and acceptance signals are end-to-end encrypted using the Olm cryptographic ratchet via `vodozemac` 0.11.1 (`SessionConfig::version_1()`):
- **A key per message:** Every message is encrypted under a unique ephemeral message key derived through the Double Ratchet algorithm, providing forward secrecy and post-compromise security.
- **Multi-device fan-out:** A sender encrypts an outgoing message individually for every verified device belonging to the recipient, as well as for each of the sender's other registered devices.
- **Session management:** Clients maintain up to 5 active Olm sessions per peer identity key (`PeerSessions`), pruning oldest inactive sessions.

### Chat keys, apart from the identity key

Design: `docs/superpowers/specs/2026-11-01-private-message-keys-design.md` (D84).

- **The identity key** identifies a person on every server and signs them in. It has nothing to do with who can read private messages: stealing it lets someone sign in as you, not read your chats.
- **The chat key:** each person has an Ed25519 chat key, made on their first device and kept sealed in the private database. Its private half never reaches a server; it moves from one of your devices to another only inside an Olm message, after you compared words on both (`ChatKeyShare`).
- **Device keys:** each device generates its own Curve25519 (for Olm Diffie-Hellman exchanges) and Ed25519 (for signing prekeys) key pair. The chat key signs them over `"opencord-device-v2"` || `device_id` || `curve25519` || `ed25519`, and every listing carries the chat key (`DeviceKeys.chat_key`). A server checks only that the signature matches the chat key named; apps decide which chat keys they trust.
- **Whose key you trust:** each contact has one pinned chat key on your device, the one on most of their devices the first time you talk. Only their devices signed by it get your messages; any other is held, listed in `SendPrivateMessage.withheld`, and what it sends shows as *"A message from keys you haven't accepted."*
- **Your own devices:** copies of your messages go only to your devices signed by your chat key. A device signed in as you with another key shows a notice on your other devices (**Approve** / **Not mine**); approving compares 16 pairing words on both devices and hands it the chat key. The desktop shows the notice on the Friends page, the phone at the top of the Messages tab. A phone that imported a desktop's identity is such a device until it's approved, and the other way round.
- **Prekeys:** Devices upload one-time Curve25519 prekeys and a fallback prekey, signed by the device's Ed25519 key over `prekey_payload` (`"opencord-prekey-v1"` || `device_id` || `key` || `fallback`). Fallback prekeys are rotated every 30 days (`FALLBACK_ROTATION_MS`).

### Comparing words

- The lock in a chat's header opens **End-to-end encryption**: 16 words in a 4×4 grid, made from your chat key and theirs (SHA-512 of `"opencord-words-v1"` and the two keys in byte order; 11 bits per word from the BIP-39 English list, `bitcoin/bips` `bip-0039/english.txt`). You both see the same words exactly when each app holds the other's real chat key.
- **They match** marks the chat verified (the lock becomes a shield); it stays verified until either chat key changes. **They don't match** shows a warning and asks you not to send anything private.
- **When their key changes** (a reinstall, or a thief or a server trying something), a banner says so. Nothing goes to the new key until you **Compare words** or **Use new keys anyway**; with none of their trusted devices left, you can't send at all. Whichever you pick, the old key's devices get nothing more.
- A new device of theirs signed by the same key needed their own approval on another device, so it's trusted at once: the chat shows *"Name signed in on a new device."*

### What servers see, and what they cannot do

- **What servers see:**
  - Who messages whom and timestamps of delivery.
  - Message ciphertext sizes (up to 32,768 bytes).
  - The number of registered devices per member.
  - Friend requests, answers, cancellations, and friend removals.
  - User privacy settings and member block lists on that server.
  - On a server that relays only between friends, each member's friends among its members.
  - Typing signals and 64-byte permission slips.
- **What servers cannot do:**
  - Read message content, edits, deletions, or relay move notices.
  - Forge messages from a device or alter message payloads without detection.
  - Make your app send to a device it made up: a device under a chat key you haven't accepted is held, and the chat says the keys changed.
  - Impersonate a user or fabricate friendships.
- **What servers can do:**
  - Servers can drop, delay, or reorder deliveries, or refuse to relay.
  - Clients protect against replay and duplicate delivery: re-delivered events or duplicate Olm messages are recognized and acknowledged without showing duplicate messages or false decryption errors.

## Relay servers and moving a chat

Private conversations are routed through a mutually shared server where private messages are enabled (`Ready.private_messages` is `true`).

- **Relay selection:** A conversation starts on the server where the interaction began (e.g. from a user profile or where a message request arrived).
- **The relay chip:** The chat header displays the current relay server. Clicking the relay chip lists mutual servers shared by both users. (Desktop only: the phone's chat header has no relay chip yet.)
- **Moving a chat:** Either user can switch the relay to another mutual server from the desktop. The mover's client sends an encrypted `RelayMoved` payload through the old relay, updates its local relay setting, and inserts a dashed `RelayDivider` with a clickable server link. The phone can't start a move yet; it shows the divider.
- **Move too:** The recipient sees a `MoveCard` in chat notifying them of the move with a **Move too** button, on the desktop and on the phone. Clicking "Move too" switches the recipient's outgoing relay to match, provided this device has joined that server.

## Server settings

Owners and anyone with **Manage server** choose in **Server settings → Private messages**:
- **Private messages:** whether this server relays them at all. Off, it refuses private requests with `PRIVATE_MESSAGES_UNAVAILABLE`; apps stop offering it as a relay. `[private_messages] enabled = false` in the config file overrides this switch, which then can't be turned on.
- **Only between friends:** messages and typing go only between two members who each list the other as a friend (`FRIENDS_ONLY` otherwise). Friend requests still go through, so people can become friends. Apps send their friend lists (`UpdatePrivacy.friend_user_ids`) only to servers with this on, and again whenever a friendship changes; a request accepted through the server, or a friend removed through it, counts at once. Turning it off forgets every list.

## Offline delivery and retention limits

Servers store undelivered events in `private_pending` until the recipient device connects and acknowledges them with `AckPendingEvents`.

### Server limits (`[private_messages]`)

Server administrators configure retention in `opencord.toml`:

```toml
[private_messages]
# Relay end-to-end encrypted private messages and friend requests.
enabled = true

# Days an undelivered event waits for an offline device (1 to 365).
undelivered_days = 30

# Maximum pending events buffered per device (100 to 100000). Drops oldest.
max_pending_per_device = 5000

# Days an inactive device may remain before being purged (7 to 365).
device_expiry_days = 60
```

Environment variable overrides:
- `OPENCORD_PRIVATE_ENABLED`: `true` or `false`
- `OPENCORD_PRIVATE_UNDELIVERED_DAYS`: `1` to `365`
- `OPENCORD_PRIVATE_MAX_PENDING_PER_DEVICE`: `100` to `100000`
- `OPENCORD_PRIVATE_DEVICE_EXPIRY_DAYS`: `7` to `365`

### Device and history constraints

- **10 devices per user:** A user may register up to 10 devices (`MAX_DEVICES_PER_USER`). Registering an 11th device evicts the device unseen for the longest time and purges its undelivered events.
- **Server membership isolation:** A device only fetches events routed through servers it is a member of and currently has joined on this device.
- **No retroactive history:** A newly registered device receives only messages sent after its registration. Once acknowledged and delivered, messages are deleted from the server and live only on user devices.

## Friends, message requests, spam and blocks

### Friends

- Friends are established through mutual consent: `SendFriendRequest` and `AnswerFriendRequest(accept = true)`.
- Each party provides the other with a 64-byte cryptographic permission slip (`sign_slip`).
- The desktop's Friends page provides tabs for **Online**, **All**, **Pending**, **Message requests**, and **Blocked**, with unread and pending count badges. The phone's Friends page (the Messages tab's header button) has **Online**, **All**, **Pending** and **Blocked**; its message requests have their own page.

### Message requests

- When a member who is not your friend messages you, the conversation appears under **Message requests**: on the desktop in the home sidebar and on the Friends page, on the phone as a row at the top of the Messages tab.
- Message requests produce no desktop notifications or sounds.
- A sticky `RequestBar` at the bottom of the chat lets you **Accept**, **Ignore**, or **Block**, on both.

### Spam threshold

- If you decline friend requests from the same user 3 times (`SPAM_AFTER_DECLINES`, 3 declines), subsequent requests from that user are classified as spam.
- Spam requests are placed in a collapsed "Spam" section on the Pending tab, making no sounds and showing no badges.

### Blocking

- Blocking a user immediately clears friendship and pending requests locally.
- Incoming messages and friend requests from blocked users are rejected with `UNDELIVERABLE`.
- Typing indicators sent to blocked users silently succeed on the server without delivery.
- The user's block list is synced to connected servers via `UpdatePrivacy` (supporting up to 10,000 blocked IDs, `MAX_BLOCKED_IDS`).

### Privacy settings

Users control incoming requests in **User Settings → Privacy** on the desktop, and **You → Privacy** on the phone, where each switch saves when touched:
- **Friend requests:** Toggle whether server members can send friend requests (`allow_friend_requests`).
- **Message requests:** Toggle whether non-friends can send direct messages (`allow_message_requests`). When disabled, strangers receive `MESSAGE_REQUESTS_CLOSED` unless they hold a valid permission slip.

## Local database and sealing at rest

Each identity stores private conversations and cryptographic keys in a local SQLite database at `<app data>/private/<public_key_hex>.db`.

### Key management and sealing

- **Chat key:** this person's chat key (§ Chat keys) is kept in the `chat_key` table, its private half sealed with the `seal` key under the label `chat_key.secret`. A chat key another device offered waits sealed in `own_devices` until **They match**.
- **Master key:** A 32-byte cryptographically secure random key.
  - **Desktop:** generated via `Random.secure()` and stored in the system keychain via `FlutterSecureStorage` under `opencord.private.key` (or profile-isolated `opencord.<profile>.private.key`).
  - **Phone:** generated by the core (`private_key_generate`, the operating system's random source through `getrandom`) and stored with expo-secure-store under the same name, `opencord.private.key`: the Android keystore's encrypted storage, or the iOS keychain with `AFTER_FIRST_UNLOCK_THIS_DEVICE_ONLY`, so it isn't carried to another iPhone by a backup. It's saved before the database is first opened with it (`mobile/src/core/privateKey.ts`); a keystore that fails to read stops the opening rather than making a new key over the old one. The phone opens the database at start, after the identity.
- **Key derivation:** Two 32-byte keys are derived via HMAC-SHA256 from the master key:
  - `pickle` key (label `b"opencord-private-pickle-v1"`): encrypts vodozemac account and Olm session states.
  - `seal` key (label `b"opencord-private-seal-v1"`): encrypts message content, contact display names, and pending outbox payloads using XChaCha20-Poly1305 with a 24-byte random nonce and authenticated column/row labels.
- **Plaintext metadata:** Timestamps, message IDs, and public keys remain unsealed to permit indexed queries and message ordering.

### Fresh start recovery

If the database file is corrupted or the system keychain key cannot open it:
1. The corrupted file is renamed to `<hex>.db.unreadable-<timestamp>`.
2. A new database is initialized with a fresh device registration.
3. The app informs the user once, the desktop with a dialog and the phone with a notice at start: *"Your private messages on this device couldn't be opened, so this device starts fresh. New messages will arrive normally."*

The identity is untouched: only this device's chat history is lost.

---

## Checking it by hand

You can test private messages end-to-end on a single development machine using two isolated profiles and a local server.

### Setup

1. Start a local server:
   ```bash
   cargo run -p opencord-server -- --data-dir target/test-server
   ```
2. Open terminal 1 for Alice:
   ```bash
   OPENCORD_PROFILE=alice flutter run -d linux
   ```
3. Open terminal 2 for Bob:
   ```bash
   OPENCORD_PROFILE=bob flutter run -d linux
   ```
4. Join both Alice and Bob to the local server using the invite link printed by the server.

#### With the phone as one side

Every scenario can be run with the phone as one of the people and the desktop as the other (or as Alice's other device in Scenario 3). The phone runs the real core, not the fake world:
1. Start the server as above, on the machine running the emulator. The emulator reaches it at `10.0.2.2:7710`; add it on the phone with **+** on the Servers tab and trust its fingerprint (docs/mobile.md, "A server for the emulator").
2. `source mobile/scripts/env.sh && cd mobile && yarn emulator`, then `yarn android` (not `yarn android:fake`).
3. Join with the server's invite on both sides. Where the steps below say "close the app", on the phone that's swiping it away from the recent apps, or `adb shell am force-stop dev.opencord.mobile` to kill it; reopening is tapping its icon.
4. Where the steps name a desktop place, the phone's is:

   | Desktop | Phone |
   |---|---|
   | The member list → a profile | A server's members (the people button) → a member |
   | Home sidebar, Friends page | The Messages tab; Friends is its header button |
   | **Friends → Pending** | **Messages → Friends → Pending** |
   | The notice about your own devices on the Friends page | The notice at the top of the Messages tab |
   | The lock in the chat's header | The same |
   | **User Settings → Privacy** | **You → Privacy** (no Save: each switch saves) |
   | Right-click a chat → **Block** | Long-press a chat → **Block** |
   | A desktop notification | None while the app is closed (docs/mobile.md, "Not there yet") |

5. To give the phone and a desktop one identity (Scenario 3): back up the identity on one (**You → Back up your identity** on the phone, the desktop's backup in its settings), move the file to the other (`adb push <file> /sdcard/Download/` or `adb pull`), and import it there (**Import a backup** on the phone's first screen; on the desktop, its import).

### Scenario 1: Friend request with one side offline

1. Close Bob's app.
2. In Alice's app, open the member list, click Bob's profile, and click **Add friend**.
3. Alice sees the button change to **Request sent**.
4. Re-open Bob's app (`OPENCORD_PROFILE=bob flutter run -d linux`).
5. Bob sees a badge on **Friends → Pending**. Bob clicks **Accept**.
6. Both Alice and Bob now see each other in their **Online** / **All** friends list.

### Scenario 2: Messages both ways with one side offline

1. Close Bob's app.
2. In Alice's app, open Bob from the Friends list or Home sidebar and send: "Hey Bob, offline test!".
3. The message shows sent status with a checkmark.
4. Launch Bob's app.
5. Bob receives the message immediately upon catch-up, unread count increments, and desktop notification shows.
6. Close Alice's app.
7. In Bob's app, reply: "Got it while offline!".
8. Re-open Alice's app.
9. Alice sees Bob's reply cleanly decrypted and placed in order.

### Scenario 3: A second device of one identity

1. Start a second instance for Alice:
   ```bash
   OPENCORD_PROFILE=alice-laptop flutter run -d linux
   ```
2. In `alice-laptop`, restore or import Alice's identity secret.
3. Before approving: send a message from Bob to Alice. Only Alice's main instance gets it; Bob's chat says Alice's keys changed. Alice's main instance shows *"A device signed in as you with different keys."* on the Friends page.
4. On Alice's main instance click **Approve**; check `alice-laptop` shows the same 16 words when it offers **Compare words**; tap **They match** on both.
5. Send a message from Bob to Alice.
6. Both Alice's main instance and `alice-laptop` receive and decrypt the message; Bob's chat shows *"Alice signed in on a new device."*
7. Send a reply from `alice-laptop` to Bob.
8. The outgoing message appears on both `alice-laptop` and Alice's main instance as a sent copy, and on Bob's app.

**With the phone** (run it both ways):
- **The phone as `alice-laptop`:** Alice's main device is the desktop. The phone imports Alice's backup (Setup, step 5) and, before approval, shows `Your other devices use different keys. Approve this device on one of them so they share your chats.` at the top of the Messages tab. Its chats have no field, so it sends nothing. Bob's message reaches only the desktop. Then, in this order:
  1. On the desktop click **Approve**: it shows 16 words. On the phone tap **Compare words**: it shows its 16 words with **They match** off and `They match works here once Your device ABCD sends its keys.`
  2. Both screens must show the same 16 words in the same order. Only then tap **They match** on the desktop, which sends the phone its keys.
  3. The phone's notice becomes `Your device ABCD wants to give this device its keys.`; its **Compare words** opens `Take its keys` with the words again. Tap **They match** there.
  4. Then steps 5–8, the reply sent from the phone.
- **The desktop as `alice-laptop`:** Alice's main device is the phone, which has chats. The desktop imports the phone's backup. The phone shows `A device signed in as you with different keys. Approve it only if it's yours.`; **Approve** opens `Approve this device` with `Check that Your device ABCD shows the same words.` Compare with the words the desktop shows; when they're the same, tap **They match** on the phone first (it sends the desktop the keys), then take them on the desktop. Then steps 5–8 with the reply sent from the desktop.
- **What to judge,** not only to run: before approval, nothing Bob sends shows on the unapproved device, and nothing it writes reaches Bob; the words match on both screens; after approval, each new message shows on both of Alice's devices, and Bob's chat says *"Alice signed in on a new device."* Messages sent before approval stay only where they were.

### Scenario 3b: Comparing words, and a stolen identity

1. In Alice's chat with Bob and in Bob's chat with Alice, click the lock. Both show the same 16 words. Tap **They match** on both; the lock becomes a shield.
2. Start a third profile with Alice's identity imported (`OPENCORD_PROFILE=thief`), and don't approve it.
3. Bob writes to Alice: only Alice's approved devices get it, and Bob's chat says Alice's keys changed, offering **Compare words** and **Use new keys anyway**. The thief's profile shows nothing.
4. The thief writes to Bob: Bob's chat shows *"A message from keys you haven't accepted."*, not the text.

**With the phone:** Bob is the phone and Alice the desktop for step 1; the phone's lock opens **End-to-end encryption** and its shield replaces the lock after **They match**. For steps 2–4 the thief is a desktop profile with Alice's identity. On the phone (Bob) the chat's field is replaced by `Alice's keys changed. …` with **Compare words** and **Use new keys anyway**, and the thief's message shows as *"A message from keys you haven't accepted."* The phone can't be the thief while it's Bob; to check the phone as the thief, run it again with Bob on the desktop.

### Scenario 4: Moving a chat and Move too

1. Have Alice and Bob join a second shared server (e.g. Server 2).
2. In Alice's chat with Bob, click the relay chip in the header (showing Server 1).
3. Select Server 2 from the dropdown.
4. Alice's chat shows a dashed `RelayDivider` with Server 2's name.
5. Bob's chat shows a `MoveCard` notifying that Alice moved the chat to Server 2, with a **Move too** button.
6. Bob clicks **Move too**. Bob's outgoing relay updates to Server 2, inserting a dashed divider.

**With the phone:** the phone is Bob only. It can't start a move (no relay chip), so Alice moves the chat from the desktop; the phone shows the card and taps **Move too**, and both sides then talk through Server 2.

### Scenario 5: Message requests on and off

1. Using fresh profiles for Charlie and Dana who are not friends:
2. Charlie sends a direct message to Dana.
3. Dana sees the message appear in **Message requests** with no notification sound or unread badge on the Home rail icon.
4. Dana opens the chat and sees the `RequestBar` with **Accept**, **Ignore**, and **Block**.
5. In Dana's app, go to **User Settings → Privacy** and turn off **Message requests**. Click **Save changes**.
6. From a third non-friend account (Eve), attempt to message Dana.
7. Eve sees an error dialog: *"Dana only accepts messages from friends."*

**With the phone:** Dana is the phone: the message waits under the Messages tab's `Message requests` row, with no badge on the tab; the chat has **Accept**, **Ignore** and **Block** in the field's place; **You → Privacy → Message requests** turns off at a touch (no Save). Then run it with Eve as the phone and note what the phone shows when it's refused.

### Scenario 6: Blocking

1. In Alice's app, open Bob's profile or right-click Bob in the sidebar, and select **Block**.
2. Confirm the block dialog.
3. Bob disappears from Alice's friends list and appears under the **Blocked** tab.
4. In Bob's app, attempt to message Alice.
5. The message fails with an undeliverable notice: Bob's message cannot be delivered.
6. In Bob's app, typing in the chat produces no typing indicator on Alice's device.
7. Alice unblocks Bob from the Blocked tab. Bob can message Alice again (as a message request).

### Scenario 7: Restarting both apps mid-conversation

1. While Alice is actively typing in the composer with unsent text, close both Alice's and Bob's apps abruptly (`SIGKILL` or closing windows).
2. Restart Alice's app. Alice's draft text is preserved in the composer.
3. Send the message.
4. Restart Bob's app.
5. Bob connects, catches up, decrypts the message, and marks it read. The conversation history remains intact on both sides without duplicate or lost messages.

**With the phone:** the phone doesn't keep unsent text in its field across a restart, so step 2 doesn't hold there (docs/mobile.md, "Not there yet"). With no connected server shared with Bob, the phone puts `You don't share a connected server with Bob right now.` in the field's place, so it can't write a message while offline. Run steps 1 and 3–5 instead (kill the phone with `adb shell am force-stop dev.opencord.mobile` mid-conversation, reopen, send), with Bob on the desktop, and again with the phone as Bob: history intact, nothing twice, nothing lost. A message caught sending when the connection drops shows a clock and goes after the next start, and one refused shows `Not sent. Tap to retry`; if neither can be made to happen by hand, note it.

### Scenario 8: A server that relays only between friends

1. As the server's owner, open **Server settings → Private messages** and turn on **Only between friends**. Save.
2. Bob, who isn't Alice's friend, messages Alice through this server. He's told the server only carries private messages between friends, and the server isn't offered in his relay menu for Alice.
3. Bob sends Alice a friend request; it goes through. Alice accepts.
4. Bob messages Alice again, at once: it's delivered.
5. Alice removes Bob as a friend. Bob's next message is refused again.
6. Turn **Private messages** off. Both apps stop offering the server for private messages; turn it back on and they register again.
