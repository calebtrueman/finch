# AppIntents

Design note updated 2026-12-27, when the comparison tests and the app sweep were last run.

AppIntents lets an app describe actions, values and records that another part of the system
can use. Finch's AppIntents framework now lets an app declare those types, read their
metadata, and run an intent inside the app. It does not claim that Shortcuts, Siri, Spotlight
or system URL routing is present.

## What Finch provides

- `AppIntents.framework` defines app intents, entities, enums, parameters, results,
  summaries, entity queries, shortcut descriptions and Assistant phrases. The comparison
  test checks their values and runs local intents.
- Entity display values, identifiers, query results and parameter defaults work in process.
  A query with no `suggestedEntities()` implementation returns no suggestions.
- URL parameters keep their title, description and default value, including the URL-specific
  initializers used by apps.
- URL representations interpolate entity properties and intent parameters. Finch encodes
  each value as one URL component. String, integer and URL values can supply a URL parameter.
- `_AppIntents_AppKit` stores entity identifiers, annotations and view callbacks on the
  owning `NSView`. It can make a display image from a system symbol.
- `_AppIntents_SwiftUI` attaches entity metadata to a view's environment and connects view
  actions to an app's `perform()` method.

- Parameters and properties take every type a value can have (numbers, text, dates,
  measurements in 22 dimensions, money, payment methods, people, places, files, enums,
  entities, recurrence rules, and collections of them), with their defaults, ranges, units,
  control styles, options providers and resolvers.
- Resolvers turn one value into another as macOS's do ("3 feet" into a length, 2.5 into 2).
- Intents can be called as functions, which checks that required parameters have values.
- Item collections, unique and transient entities, enums that are entities, enum URLs,
  assistant schemas, predictions, shortcut parameter presentations, summaries' conditions,
  deprecated and migrated intents, and entities attached to user activities and to
  searchable items.

The declarations that come in families are not in the repository: `gen-declarations.py` reads
their signatures from the SDK's module interface when AppIntents is built and gives each a
body that ends in one stored form (`Parameters.swift`). The builders' overloads by number of
arguments are counted out by the same script.

What needs a service Finch doesn't have:

- Asking for a value, a choice or a confirmation throws, as it does on macOS for an intent the
  app performs itself. There is no system to run intents for the app yet.
- Donations are kept for the life of the process, where the app can delete them again. Nothing
  suggests them.
- Shortcut registration, snippets outside the app, Focus filters, workouts and opening
  universal links record the request as unavailable (`AppIntentsSystemServices`).
- Relevant intents: RelevanceKit's contexts are kept, archived and compared as on macOS, and
  nothing suggests a widget by them. AppIntents gives out RelevanceKit's symbols, for apps built
  before macOS 26.
- An app intents extension takes the connections made to it, and answers nothing on them.
- `IntentParameterDependency` has no value: nothing edits a widget's configuration.

## Open

- Extensions are never started: Finch has no register of them. ExtensionFoundation has the
  extension's side (`AppExtension` and its `main()`, configurations, extension points), and not the
  host's (`AppExtensionPoint.Monitor`, `AppExtensionIdentity`, `AppExtensionProcess`). `main()`
  serves the connections and sessions of a process that launchd started for them
  (extension-main-test, whose XPC services become the extensions).
- `EntityIdentifier(activityIdentifier:)`: it needs the app's entity types by name.
- Dates within a sentence: the date resolvers read text that is a date and nothing else, until
  Finch's data detector knows dates.
- The error a resolver throws for a value out of range isn't compared: nothing public makes a
  resolver's context with a range.
- Private API that Mail, Books, Freeform and Podcasts import (updatable entities, generated
  dialogs, media items).

Two differences are deliberate: `IntentPaymentMethod.icon` and an `IntentPerson` parameter's
`parameterMode` give back what was set. macOS 26.4 gives nil for both.

## App sweep

The table counts what 101 apps import and Finch lacks. A pair is one app and one symbol.

| AppIntents | Apps | Unique | Pairs |
|---|---:|---:|---:|
| 2026-10-17, before | 15 | 514 | 628 |
| 2026-10-17, after | 15 | 267 | 315 |
| 2026-12-27, before | 16 | 267 | 329 |
| 2026-12-27, after | 10 | 126 | 131 |

What remains is private: see Open. [APPINTENTS-MISSING-2026-10-17.tsv](APPINTENTS-MISSING-2026-10-17.tsv)
is the older list; `tools/app-sweep.py --symbols` prints the present one.

## Checks

`tools/host-tests.sh` runs these on Apple's framework and on Finch's and compares them:
`appintents-test`, `appintents-values-test` (parameters, properties, resolvers, collections,
URLs, calls), `appintents-local-test` and `appintents-swiftui-test`. None of them donates to
the system or registers anything.
