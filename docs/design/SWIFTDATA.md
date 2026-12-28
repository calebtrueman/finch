# SwiftData

`userland/SwiftData` is Finch's own SwiftData, written to the public interface of the SDK's and
measured against macOS's. It keeps its data with Finch's Core Data, as Apple's does with theirs, so
a store that one of the two wrote opens in the other: the managed object model made of a schema has
the same entities, attribute types and version hashes, and neither has to migrate it.

## Parts

- `Schema.swift`: schemas, entities, attributes with their parts, relationships, indexes and unique
  constraints, and what `@Model` says of a class. A property that is a structure or an enum becomes a
  composite attribute: its fields and cases are read from the type's own description in the binary.
- `Model.swift`: what a model's properties read and write. Each model has one state (its phase, its
  values, what it is related to and what changed), shared by the parts that its class and that
  class's superclasses have. Both ends of a relationship are kept in step, with or without a context.
- `Context.swift`: `ModelContext`: inserting, deleting by the rules, fetching with what isn't saved
  yet, saving, undo, notices and autosave, and the actors' executor. It knows nothing of the kind of
  store: it hands over snapshots and gets them.
- `Container.swift`, `DataStore.swift`: containers, configurations, and the protocols for stores of an
  app's own. A store that prefers to have filters or orders done in memory has them done there.
- `DefaultStore.swift`: the store on Core Data. One Core Data context reads for each `ModelContext`;
  each save has a new one. It also has migration plans, whose stages are run one after another.
- `Predicate.swift`: `#Predicate` as an `NSPredicate`. What has no counterpart is an error.
- `Coding.swift`: values as the store has them. Numbers, text, dates, data, UUIDs and URLs are kept as
  they are (an unsigned number as the signed one with its bits), arrays and sets of those by a
  transformer, other `Codable` types as JSON.
- `History.swift`, `Identifiers.swift`: persistent history with its tokens, and identifiers.

## Differences that are meant

- `rollback()` gives a changed model the values it had, as documented. macOS leaves the new ones.
- A save writes the properties that changed. macOS writes all of a changed model's, over what another
  context has saved since.
- A model that was inserted and deleted again leaves nothing to save.
- `Schema ==` compares what the schemas have. On macOS schemas with other entities can be equal.
- `$0.title.count == 1` in a predicate counts the characters. On macOS it matches nothing.
- `ModelConfiguration`'s CloudKit databases are kept, and nothing is synchronised: there is no
  service to do it.

Earlier versions of Finch kept a container in a JSON file next to where the store belongs
(`NAME.finch.json`). It isn't read any more.

## Tests

`swiftdata-schema-test` (descriptions, JSON, and the managed object model with its hashes),
`swiftdata-context-test`, `swiftdata-store-test` (predicates, and a store of the test's own) and
`swiftdata-migration-test` run on Apple's framework and Finch's and must print the same. The last
writes a store with each and reads it with the other, then moves it to later schemas.
