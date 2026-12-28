# GameKit.framework

Date: 2026-12-28

## What this covers

Finch has no Game Center, and its GameKit (`userland/GameKit`, Objective-C with a little
Swift, written for Finch) says so the way macOS does: it behaves as a Mac on which **nobody
is signed in to Game Center**. A game that links GameKit starts, asks for its player, hears
that there isn't one, and goes on without. Nothing in it contacts a server, Apple's or
anyone's.

| File | What is in it |
| --- | --- |
| `GKRecords.m` | constants, errors with their texts, the records behind the objects |
| `GKPlayer.m` | players, guests, the local player, saved games |
| `GKScores.m` | achievements, leaderboards, scores, challenges, party codes |
| `GKMatches.m` | match requests, matches, turn-based matches, voice chat, the old game sessions |
| `GKControllers.m` | Game Center's panels, the access point, banners |
| `GameKit.swift` | what the Swift module adds |

## Signing in

Setting `authenticateHandler` calls the handler once, later, on the main queue, with no panel
and `GKErrorCancelled`, which is what a Mac answers whose user has declined to sign in.
`isAuthenticated` stays false and no notification is posted. The local player is called
"Unknown" and has no ID that lasts.

Everything that needs Game Center's service then answers `GKErrorNotAuthenticated`, on the
main queue after the call has returned. The exceptions are macOS's as well:

- Saved games answer `GKErrorUbiquityContainerUnavailable`: they are files in iCloud Drive.
- `loadFriends:` answers that the game's Info.plist gives no reason, if it doesn't, and with
  no network that the server can't be reached.
- `GKGameSession` and the calls that take player IDs as text were given up by Apple. They
  answer `GKErrorAPIObsolete` before the call returns.
- Requests are checked first where macOS checks them: a wrong turn-based request answers with
  each thing that is wrong with it, and what macOS raises an exception for raises it here.

macOS also refuses multiplayer games where Screen Time forbids them. Finch has no such
setting, so those properties are always false.

## Objects

What a game makes for itself (achievements, scores, match requests, guests) has macOS's
starting values, equality and texts, and its archives have macOS's classes and keys. IDs of
players are the text "playerID is no longer available" where macOS says that, and
`gamePlayerID` and `teamPlayerID` are made up for as long as the process runs, as
`scopedIDsArePersistent` says.

Game Center's panels open with one sentence, that nobody is signed in, and a button that tells
the delegate the player is done. `GKDialogController` and the access point show an alert with
that sentence. The access point is never visible. Banners need no player, and are shown.

## Not there

These are left out, not stubbed:

- Activities and challenges made from definitions: `GKGameActivity`'s instance methods and
  `startWithDefinition:`, and what `GKGameActivityDefinition` and `GKChallengeDefinition` have
  beyond their class methods (in Swift, `playerRange` too). Only Game Center has definitions,
  and macOS stops a program that makes one itself.
- `GKSession`, which connects nearby Macs, and `GKVoiceChatService`.
- The private Game Center interface that macOS's GameKit re-exports: most of the 4,585 names
  that [COMPATIBILITY.md](../COMPATIBILITY.md) counts for GameKit.
- The texts of errors Finch never gives, and challenges in an archive made on a Mac.

## Tests

- `gamekit-test` runs on macOS's GameKit and Finch's and is compared: constants, new objects,
  equality, archives, ranges, exceptions, party codes, what was given up, and panels (made, not
  shown). It never signs in or loads anything. GameKit isn't linked but loaded once the test has
  given up the network and nearly every service for itself; if it can't, it does nothing.
- `gamekit-signedout-test` runs only on Finch's: 50 checks of the answers above, against what
  was read from macOS's. Given macOS's GameKit it stops at once, so it can't touch an account.
