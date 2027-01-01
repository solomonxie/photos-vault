# Albums, groups and the utility screens

Every screen here is the same day-grouped grid with a different title and a
different long-press action set — never a new tier to learn.

## Album  `lib/viewer/album_screen.dart`

```
 ‹              Nature                            ＋   → Add Photos
 Add a note about this album                          ← inline, editable
 Tags   ( hiking ⊗ ) ( 2026 ⊗ )                   ⊕
 ┌──────┬──────┬──────┐
 │      │      │      │
 └──────┴──────┴──────┘
 empty   No photos in this album.
 hold ▸  ♥ Favorite · ▤ Use as Album Cover · ▤− Remove from Album ·
         👁⃠ Hide · 🗑 Delete !
 delete album (from the library card's long-press)
 ⇒ Delete this album?  The photos and videos inside stay in your library.
```

## Notes  `lib/viewer/album_notes.dart` · `note_editor.dart`

Under the grid of an album, a hidden album, Favorites and a group.

```
 NOTES  24                              ⊕
 🔍 Search Notes                            from 6 notes; opens every match
 December  6                            ⌄   newest months open until 8 show
 ┌──────────────────────────────────────┐
 │ text, up to six lines, links tappable│   tap ▸ read, edit, delete
 │ Dec 30, 2026 9:41 PM                 │
 └──────────────────────────────────────┘
 November  5                            ›   tap ▸ opens in place
 Earlier in 2026  9                     ›   past four months: by year
```

## Favorites · group (place) · Recently Deleted

```
 ‹            Favorites                  hold ▸ ♡ Unfavorite · 🗑 Delete !
 empty  No favorites yet.

 ‹              Kyoto                    hold ▸ ♥ · 👁⃠ Hide · 🗑 Delete !
        ↑ the place name; 12 photos

 ‹        Recently Deleted               hold ▸ ↩ Recover
 empty  No recently deleted items.              🗑 Delete Permanently !
 ⇒ Delete Permanently?  This can't be undone.
```

Only what can actually come back is listed here. A photo deleted before it
was ever backed up has nothing behind it — no cloud copy, no thumbnail, no
file — so it is dropped on the spot instead of sitting in the bin as an
empty tile. (iOS keeps its own copy in Photos' Recently Deleted for 30
days; restoring it there brings the photo back as a new one, without the
tags and people this app had on it.)

## Hidden — passcode first  `lib/viewer/private_album_gate.dart`

The group of photos sharing a passcode hash **is** the album: there is
nothing to distinguish "enter" from "create", so the popup never asks.

```
 ┌──────────────────────────────────┐
 │  Private Album                ✕  │
 │  Enter a 4-digit passcode.       │
 │        ●  ●  ○  ○                │ ← four dots fill left to right
 │      ⓵   ⓶   ⓷                   │
 │      ⓸   ⓹   ⓺                   │   round keys, sized off the sheet
 │      ⓻   ⓼   ⓽                   │   width — a passcode is typed
 │           ⓪   ⌫                  │   without looking
 └──────────────────────────────────┘
 the 4th digit submits — no Enter, no Create, no Cancel button
```

```
 ‹   Private Album                              ⋯ / Cancel
 3 items · 42.1 MB
 ┌──────┬──────┬──────┐
 │      │      │      │
 └──────┴──────┴──────┘
 empty   Nothing here yet.
 ⋯ ▸ Add                              → picker over the whole library
     Select                           → selection mode
     Delete Private Album  !          ⇒ Delete this private album?
                                        Moved photos return to your library.
                                        Nothing is deleted.
 hold ▸ ♥ · 👁 Remove from Private Album · 🗑 Delete !
 selected ▸ [ Recover 2 to Library ]
 ⚠ One photo could not be put back into Photos. It is still here.

 ── scrolled to the bottom, under the grid ──────────────
 [ Move from Library ]                    ← where the photos end
 BACKUP
 This album is backed up with the rest of your library.
 Hiding a photo takes it out of Photos, so this app holds
 the only copy of it on this device.
 Backed up, it goes to your buckets like every other photo:
 same folders, and its filename is replaced by an id, so
 nothing up there marks it as hidden. The photo itself is
 not encrypted — anyone who can read your bucket can open it.
 A lost, broken or wiped phone does not take these photos
 with it.
```

Hiding is two halves, always together: tag the record with the passcode hash
**and** take it out of the OS photo library. Tagging alone leaves the photo
sitting in Photos, which is the one outcome a hidden album must not produce.

The **Hidden row in More carries no count** (`library.md`). A number
there answers "is there a hidden album, and how big is it" for anyone
holding the phone, before a digit of the passcode is typed — which is the
one question the gate exists not to answer.

### One confirmation, and it is the system's

Hiding used to put up two dialogs of our own — "Hide N photos?" before, and
"Still in Photos for 30 days" after — around the OS prompt in the middle,
which iOS raises *per `deleteWithIds` call*, so hiding twenty photos meant
twenty of them in a row.

Now: none of ours, and **one** system prompt for the whole group
(`LibraryCustody.takeOutMany` copies every original out first, then calls
`deleteManyFromLibrary` once). The photos were already selected; asking
again first is asking a question already answered, and two dialogs in a row
saying nearly the same thing is how people learn to tap through both. The OS
sheet lists exactly what is about to go, which is the confirmation that
actually carries information.

The 30-day Recently Deleted caveat still has to be said — it is the largest
hole in the design — but it belongs where it can be read rather than
dismissed: the album footer, and the first line of **How this works**.

### Backup is not a choice any more

Everything hidden is cloud-native: hiding a photo *is* sending it to the
bucket, encrypted, as a carrier (`docs/design/hidden-backup/DESIGN.md`).
A per-album "back up this album" switch contradicted that — turning it off
meant the app container held the only copy, unencrypted, forever. It and
`PrivateAlbumSync` are gone.

The one fork left is whether a bucket exists at all, which is not a
preference but a fact, so the footer states it rather than offering it:

```text
 ── scrolled to the bottom, under the grid ──────────────
 [ Move from Library ]                    ← where the photos end
 BACKUP
 These photos live in your bucket, encrypted.
 Hiding takes a photo out of Photos, and what leaves this
 phone is an ordinary-looking picture with yours encrypted
 inside it. Only your passphrase opens it.
 Nothing about it stays here — no file, no thumbnail, no
 record — so this album needs a connection to show anything.
 Photos keeps what it deletes for 30 days. Hiding isn't
 finished until you empty its Recently Deleted.

 HOW THIS WORKS
 • Every code opens an album. A code nobody has used opens…
 • Hiding takes the photo out of Photos. This app becomes…
 • What goes to your bucket looks like an ordinary photo…
 More                                     ← seven more bullets
```

**Three bullets, then More.** The full list is ten plain sentences about
decisions somebody wants to read once, before trusting this with anything —
no wrong passcode, the decoy, where the key comes from, what stays on the
phone, what an attacker who has read the source can still tell. All ten
unasked-for is a wall on the screen the photos are on; three is enough to
decide whether you want the rest.

**The album's own actions live behind `•••`** — add a passphrase, forget it
on this phone, delete the album. A row of them across the title bar read as
a toolbar of unrelated verbs, with `Delete Private Album` in red one tap
from `Add`. `Add` moved to the end of the grid, where you are when you want
another photo.

## Photo picker  `lib/viewer/asset_picker_screen.dart`

```
 ‹          Add Photos                        Add 3
 ┌──────┬──────┬──────┐
 │  ✓   │      │  ✓   │     tap toggles; the title counts
 └──────┴──────┴──────┘
 empty  No photos available to add.
```

## Hidden: what the phone is holding  `lib/viewer/private_album_screen.dart`

Hidden photos are kept on the phone as encrypted carriers, so the album works
with no network and no bucket (`docs/design/hidden-backup/DESIGN.md`). That
makes "how much is this costing me" a real question, and gives the album a
second verb.

```
 ‹ Cancel            Hidden                      Select  ⋯

 12 items · 3.4 GB                     ← both grids, one number
 8 hidden photos on this phone · 3.4 GB   ← what is held in full

 ▦ ▦ ▦ ▦        ← long-press a tile to select
 ▦ ☁ ▦ ☁        ← ☁ bottom-left: in the bucket only, opens after a download
 ▦ ▦ ✓ ▦        ← ✓ top-right while selecting

 3 on this phone · 1 in the bucket only
 [ Free Up 3 ]        [[ Download 1 ]]
```

```
 ⋯ ▸ ┌─────────────┬─────────────┐
     │  ▶ Slides   │ ⤨ Randomize │   Slides: the grid's order from its top,
     └─────────────┴─────────────┘   stills on this phone only
       Add a passphrase · Find Hidden Photos in Bucket
       Forget on This Phone ! · Delete Hidden Album !
```

Randomize shuffles again each time, adds "Random order" to the count line,
and is forgotten when the album closes: it always opens by date.

- **Two verbs, both always shown, each dead when it would do nothing.** A
  mixed selection is the normal case, and a bar whose buttons appear and
  vanish as tiles are tapped is harder to aim at than one whose buttons grey
  out. The count is in the label, so which one applies to what is legible
  before the tap.
- **The badge goes on the exception, not the rule.** Only bucket-only tiles
  are marked, so the marked ones answer "what would I have to wait for".
- **Bucket-only photos come down by themselves while the album is open**,
  newest first, one at a time. The line under each says where it is: moving
  blue is coming down, still blue is in line (or waiting for Wi-Fi), dashed
  red failed and is tried again next time the album opens.
- **Freeing is refused per photo when the bucket cannot be shown to have it**,
  and the result says how many were left behind and why. Freeing space must
  never be how a hidden photo stops existing.
- **Two selection modes, not one.** The local grid (photos hidden but not yet
  filed) offers "Move to Library"; the bucket-side grid offers these two. One
  mode over both would put verbs on photos that cannot do them.
