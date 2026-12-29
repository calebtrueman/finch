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

## With SwiftUI and with Core Data

`userland/_SwiftData_SwiftUI` and `userland/_SwiftData_CoreData` are the two frameworks that a program
gets when it imports SwiftData and SwiftUI, or SwiftData and Core Data.

- `Query.swift`: `@Query` and the environment's context. A query fetches when its view is made again or
  when what it finds may have changed: something in the context did, another context of the container
  saved, or anything else wrote to the file (another container, a batch, another process). The last is
  Core Data's remote-change notice. The context says once that it changed, until something fetches.
- `Containers.swift`: `modelContainer` and `modelContext` on views and scenes. A container described by
  its models is made once and kept with the view or scene. With undo it takes the window's undo
  manager; a scene's follows the window that is in front.
- `Documents.swift`: `DocumentGroup` for models. A document is a package with the store in it
  (`StoreContent`). A new one's store is in a temporary directory. Saving in place saves the context;
  saving elsewhere copies the store, and the open one moves there. Reverting is a rollback.
- `_SwiftData_CoreData` gives a schema's managed object model, alone or merged with another.

SwiftData gives these two what isn't public through three C-named functions at the end of
`Context.swift`, and SwiftUI has the `SwiftData` SPI for document packages and stored values.

## Limits and offsets

A descriptor's limit and offset are for the stores. What isn't saved comes on top of that, in order,
and the limit is applied again: with five models that were only inserted an offset of 1 leaves none
out. This is measured on macOS.

A fetch gives a model that the context has already the store's values, unless something of it isn't
saved. macOS doesn't tell the model's observers of that, and neither does Finch.

## Differences that are meant

- `rollback()` gives a changed model the values it had, as documented. macOS leaves the new ones.
- A save writes the properties that changed. macOS writes all of a changed model's, over what another
  context has saved since.
- A model that was inserted and deleted again leaves nothing to save.
- `Schema ==` compares what the schemas have. On macOS schemas with other entities can be equal.
- `$0.title.count == 1` in a predicate counts the characters. On macOS it matches nothing.
- `fetchCount` counts what the same fetch finds. On macOS the count of a limited fetch is of other
  models than the fetch's when some aren't saved, and can differ from one run to the next.
- An offset without a limit works. On macOS it ends the program when the models are saved.
- `@AppStorage` of an optional identifier removes the value when it is set to nil. macOS keeps the old.
- `ModelConfiguration`'s CloudKit databases are kept, and nothing is synchronised: there is no
  service to do it.

Earlier versions of Finch kept a container in a JSON file next to where the store belongs
(`NAME.finch.json`). It isn't read any more.

## Tests

`swiftdata-schema-test` (descriptions, JSON, and the managed object model with its hashes),
`swiftdata-context-test`, `swiftdata-store-test` (predicates, and a store of the test's own) and
`swiftdata-migration-test` run on Apple's framework and Finch's and must print the same. The last
writes a store with each and reads it with the other, then moves it to later schemas.
`swiftdata-swiftui-test` does the same for queries, containers, stored identifiers and models merged
with Core Data's. `swiftdata-document-app-test` runs a document app on Finch only.
