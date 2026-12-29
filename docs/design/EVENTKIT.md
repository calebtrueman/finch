# EventKit

`userland/EventKit` is Finch's EventKit: calendars, events, reminders, alarms, recurrence rules,
predicates and change notifications over a store of Finch's own. All of the public API that macOS
has is there, but for what is listed under Open.

| File | What it has |
|---|---|
| `EKRecurrence.m` | rules, their ends and days, and the dates that a rule makes |
| `EKObjects.m` | calendars, sources, events, reminders, alarms, places, participants |
| `EKEventStore.m` | the store: its file, saving, removing, fetching, notifications |
| `EKAccess.m` | what the user lets each program do |
| `EKVirtualConference.m` | what a video conference extension is made of |
| `EventKit.swift` | the typed message of a store's changes |

## The store

One property list per user, `~/Library/Application Support/Finch/Calendars.plist` (mode 0600). A
record is a dictionary, and every object is a view of one: `hasChanges` compares it with the record
as it was saved. A save takes a lock (`Calendars.lock`), reads what is there by then, puts its changes
in and replaces the file, so programs that write at once don't lose each other's. What is saved with
`commit:NO` stays in the store object until `commit:` or `reset`. A file that isn't a store is left as
it is and never written over.

A new user has one source, "On My Mac" (`EKSourceTypeLocal`), with the calendars Home and Work and the
list Reminders. There are no accounts and nothing is synced, and the sources say so: there is no
other. The store is made when a program that has access first uses it; one without leaves nothing.

Changes are told as `EKEventStoreChangedNotification`, on the main thread, by every store object of
the program, and by those of others through a distributed notification.

**Series.** A repeating event is one record; a fetch makes its occurrences, which share its item
identifier and have their own `occurrenceDate`. Changing one (`EKSpanThisEvent`) saves it as a record
of its own that names the series and the date it was to be, and the series leaves that date out.
Changing it and those after it ends the series before it and begins another. Removing works the same.
Days and events without a time zone are kept by the clock, so they stay on their day wherever the
user goes.

## Rules

Rules are RFC 5545's, as macOS has them. What macOS does was measured by asking its own generator
(`EKRecurrenceGenerator`) for the dates of an event that isn't saved:

- the first date always counts, whether the rule has it or not; `UNTIL` includes its moment;
- `DAILY` goes by `BYMONTH` and `BYDAY`, and by `BYMONTHDAY` only together with `BYMONTH`;
- `WEEKLY` goes by `BYDAY` (without numbers), `BYMONTH` and `BYSETPOS`; weeks begin on Monday;
- `MONTHLY` and `YEARLY` without a day take the last day of a month that is too short, but skip it if
  the rule has `BYMONTH`; an asked-for `BYMONTHDAY=31` always skips;
- `YEARLY` with days but no months stays in the first date's month; `BYYEARDAY` is limited by
  `BYMONTH`; `BYWEEKNO` gives nothing;
- a time that a day leaves out (the clocks go forward) is an hour later on that day.

Of 25,000 rules at random 73 differ, all where macOS's answer isn't the rule's, and Finch keeps to the
rule: macOS forgets `COUNT` or takes the month's last day with some `BYSETPOS`, carries the hour of a
clock change into the weeks after it, and adds dates of the first month to a monthly rule for another.

## Access

A program has none until the user allows it, as on macOS: `authorizationStatusForEntityType:` is
`NotDetermined`, there are no calendars and saving fails with `EKErrorEventStoreNotAuthorized`. The
first request asks the user with an alert (`CFUserNotification`) that shows the program's own usage
description. The answer is kept per program, by bundle identifier or path, in
`~/Library/Application Support/Finch/Privacy.plist`. Without a usage description nobody is asked and
access isn't given. A program that may only add events sees the default calendar and no events.

This binds EventKit and isn't a wall: a program outside a sandbox can read the user's file, or write
the answers. A service that holds the store and the answers would be one.

## Tests

- `eventkit-test` (Apple's and Finch's, diffed): rules and 3,000 at random, alarms, places, unsaved
  events, reminders and calendars, a store without access, predicates. It never asks for access.
- `eventkit-swift-test` (diffed): the Swift half.
- `eventkit-store-test` (Finch's alone, in a fresh home, against its `.expected`): everything above
  about the store, with six programs writing at once. `watch` checks that a program hears of
  another's changes; it needs `finch-distnoted`.

Apple's store with access was never compared, since that takes somebody's calendars. What it does
with saved events follows the documentation and the headers, not measurements.

## Open

- The question to the user has not been seen on screen, and no test asks it.
- No accounts, syncing, subscribed or birthday calendars. Nobody can be invited, so `attendees` and
  `organizer` are nil.
- Nothing delivers alarms: they are kept, and no agent watches them.
- Completing a repeating reminder doesn't make the next one.
- `-[EKParticipant ABPersonInAddressBook:]` (deprecated) is missing.
- EventKit's public API has no way in or out for iCalendar files, so there is none here.
- EventKitUI is only for Mac Catalyst on macOS (it is made of UIKit), so it isn't built.
- A new calendar without a source refuses changed alarms on macOS (error 40) before it says that
  there is no access; Finch says the latter.
