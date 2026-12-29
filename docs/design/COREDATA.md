# CoreData

Finch builds its own `CoreData.framework` at Apple's install path. It follows the
SDK's Objective-C API and adds the Swift calls apps import from CoreData. The
framework reads compiled `.mom` and `.momd` models by unarchiving the model
objects Apple writes into them. No Apple framework binary or model from an app
ships with Finch.

The first store implementation covers SQLite and in-memory stores. SQLite uses
Finch's pinned, public-domain SQLite 3.54.0 build. A comparison test loads a
compiled two-entity model, saves records and follows a to-one relationship. It
also checks that Apple's store opens in Finch and Finch's store opens in Apple.
The test compares the fetched rows and count, ignoring only the first line that
shows which CoreData image loaded.

Contexts support inserting objects, saving, rolling back, child-context saves,
queued work, notifications, and merging another context's save. Fetches apply
Foundation predicates and sort descriptors, then honor offsets and limits.
Stored attributes include strings, numbers, dates, decimals, binary data,
UUIDs, URIs, transformable values (through their value transformer) and
composite attributes (kept as property lists). Derived attributes take their
values when an object is saved. Faults load one row at a time. To-one
relationships are columns; to-many relationships load through the inverse
column, and setting either side of a relationship keeps the inverse in step.
The in-memory store uses a private SQLite memory database.

Custom stores work as on macOS. `registerStoreClass:forStoreType:` records the
class; the coordinator creates it, reads its metadata (typed by the store
class and stamped with the model's version hashes) and, for an atomic store,
loads its cache nodes. An `NSIncrementalStore` answers fetches itself, fills
faults through `newValuesForObjectWithID:` and `newValueForRelationship:`, and
receives `obtainPermanentIDsForObjects:` then an `NSSaveChangesRequest` on save.
An `NSAtomicStore` is fetched from its cache nodes; saving makes nodes for
inserted objects, updates the others, removes deleted ones and calls `save:`.
Object IDs of custom stores carry the store's reference object
(`x-coredata://<store UUID>/<Entity>/p<reference>`).

Migration covers the common cases. Opening a SQLite store whose model gained
entities, attributes or to-one relationships, or renamed them through renaming
identifiers, brings the tables up to date in place when the store options (or
the store description's defaults) allow automatic migration and inference;
without them the open fails with 134100 as on macOS. Finch compares the
store's tables with the model rather than looking for the old model, so stores
written by macOS migrate too. `NSMigrationManager` runs mapping models through
entity migration policies (create instances, then relationships, then
validation and save), and inferred mapping models match Apple's
(`IEM_Copy_`, `IEM_Transform_`, `IEM_Add_`, `IEM_Remove_`).

`NSBatchInsertRequest` (objects, dictionary and managed-object handlers),
`NSFetchRequestExpression`, and `NSPersistentCloudKitContainer` are present.
The CloudKit container keeps its stores local, as Core Data does without an
iCloud account: record lookups return nothing and event requests return no
events.

Comparison tests (`coredata-test`, `coredata-stores-test`,
`coredata-classes-test`, `coredata-migration-test`, `coredata-hash-test`) prove these paths match
macOS; they do not prove every CoreData option or every store schema used by
every app.

Version hashes are Core Data's own: SHA-256 digests over the same fields in
the same order (a property's name, flags and modifier; an attribute's type and
storage flags; a relationship's destination, inverse and counts; an entity's
name, parent, sorted properties, modifier and uniqueness constraints; derived
attributes by their expressions and composites by their elements), so model
checksums and store metadata agree with macOS (`coredata-hash-test`). Stores
Finch writes open on macOS without migration, `mergedModelFromBundles:forStoreMetadata:`
finds older model versions inside `.momd` bundles, and
`mappingModelFromBundles:` finds Xcode-compiled `.cdm` mapping models by their
hashes.

The XML store (`NSXMLStoreType`, `NSXMLObjectStore`) is an atomic store in Core
Data's XML format: the store's UUID, last object number and metadata plist, then one
element per object with typed attributes and relationships by id reference. Text
escapes `&`, `<`, `>` and UTF-16 surrogates as `\u` with the unit's bytes swapped, as
Apple's does, so macOS reads Finch's files and Finch reads macOS's
(`coredata-xml-test`, which saves and reads them through `NSPersistentDocument`).

The binary store (`NSBinaryStoreType`, `NSBinaryObjectStore`) is an atomic store in
Core Data's binary format: `CoreData`, big-endian 64-bit words for the format version,
the metadata and object-map archives' offsets and lengths and the last primary key,
then the two keyed archives. The map holds one `NSDictionaryMapNode` per object (entity
name, primary key, attribute values ordered by name with a null per relationship,
related keys by relationship name); transformable values are archived as themselves.
`coredata-binary-test` reads and writes it across systems.

A context with an undo manager registers one undo action per processed event
(`CDUndo.m`): what each object was before it first changed, put back by undoing and
taken again for redoing, before and after saves. `migratePersistentStore:` writes a
store's objects to a new store of any file type; contexts follow it through the
coordinator's stores-changed notification, keeping their unsaved changes
(`persistent-document-test`).

Build the dependency and framework with:

```sh
tools/build-system.sh libsqlite3 CoreData
```

Build and run the host comparison with:

```sh
make -C userland/tests ../../build/userland/finch-coredata-test
tools/host-tests.sh coredata-test
```

## Classes and fetched results controllers

Classes are known by the entities that name them in the models coordinators use, for
`+entity`, `+fetchRequest`, `init(context:)` and the accessors of `@NSManaged` properties, which
have the types the properties are declared with. As on macOS, `+entity` is nil (with a message)
before a coordinator has the model and when two models name the class.
`coredata-entities-test` compares these, and what a fetched results controller tells its
delegate, with Apple's. The controller fetches again at each change of its context and tells the
difference, so the order of moves and updates may differ from Apple's; there are no caches.
A request's limit and offset are for the first fetch only, as on macOS: afterwards what changes
and matches joins the objects, wherever it falls.

## 2026-12-28, the SQLite store, history and conflicts

The SQLite store is laid out as macOS's is, so each system opens the other's stores with everything
in them (`coredata-sqlite-test` writes one with every kind of property on both and reads it on both).

- `CDSQLiteMap.m` turns a model into tables: an entity and its subentities share one, columns are
  named and ordered as Apple's are, a to-one relationship to an entity with subentities has a column
  for the entity, ordered relationships have a `Z_FOK_` column with places from 2048 in steps of
  1024, many-to-many relationships have a `Z_<n><NAME>` table (one that is its own inverse has a row
  for each end), and composites have a column for each element. A to-many relationship without an
  inverse has its column in the other entity's table, so its targets count as changed too.
- `CDSQLiteStore.m` reads and writes rows, keeps long data in `.<store>_SUPPORT/_EXTERNAL_DATA` from
  128 KiB, and settles unique values by the context's merge policy.
- `CDSQLiteSchema.m` makes and migrates the tables, takes over stores earlier versions of Finch
  wrote, and keeps the model in the store (`Z_MODELCACHE`), where
  `cachedModelForPersistentStoreAtURL:` finds it.
- `CDHistory.m` keeps the persistent history: transactions, changes with their properties and
  tombstones, requests by token, date, transaction or predicate, deletion, expired tokens (134301)
  and the remote-change notice. With `NSPersistentStoreRemoteChangeNotificationPostOptionKey`
  every coordinator that has the file open is told of a write, in every process: the writer posts
  a notify(3) name made of the file's path (`org.finch.coredata.remote-change.HASH`).
- Files: replacing a store copies it with SQLite's own backup, so what is still in the log and what
  others have open is taken along, and external data too. Destroying one empties it and leaves the
  file. `setURL:forPersistentStore:` opens the store at the other place for the same contexts.
- Models are merged as copies. An entity that two models have the same way is one, and one that they
  have differently raises. (macOS doesn't look at an attribute's default value for that.)

A save looks at the version of each row it changes or deletes. When another context or process has
changed or deleted the row since, the merge policy settles it, or the save fails with
`NSManagedObjectMergeError` and its conflicts. Merging another context's save and refreshing with
changes kept read the row again, with its version. After a saved deletion the object has left its
context (`coredata-conflicts-test` has these under every policy).

`CDValidation.m` checks what is saved by the model: values that have to be there, how many a
relationship may have, a property's predicates with their warnings, and deletes that a rule denies,
all told at once with Apple's codes and user info. The setters refuse a value of the wrong class
(`coredata-validation-test`). `CDPredicate.m` puts the context's own objects in place of the
identifiers and other contexts' objects that a predicate names; batch updates and deletes change the
store alone (`coredata-objects-test`). Two things are macOS's alone, because it asks SQL: `a != object`
leaves out the rows whose `a` is nil, and `SELF.objectID` is refused in a SQLite store.

Models archive in Apple's format in both directions. A subentity has its own copies of what it
inherits. `CoreDataErrors_Generated.swift` is written from the SDK by `tools/gen-coredata-errors.py`;
`coredata-overlay-test` checks every code, the overlay's types and calls, and history requests.
The overlay's types are resilient where Apple's are: a frozen one is passed another way, and an app
that used it would crash.

Open:

- The table of a many-to-many relationship is named after one of its sides, and its bit in a
  history change has a place, both by an order of Apple's that isn't known. Finch reads the names in
  a store that is there and uses its own order in a new one. The objects are right either way, but
  which many-to-many relationship of several a change in the *other* system's history names can be
  wrong.
- The target of a to-one relationship without an inverse isn't counted as changed.
- A model in use can still be changed: macOS raises "Can't modify an immutable model."
- A fetch reads the objects it finds again unless they have changes; on macOS those already read
  keep their values until they are refreshed.
- A conflict with another process is told with the store's values as the cached ones; macOS has the
  coordinator's as well.
- `NSStoreModelVersionHashesDigest` isn't in the metadata, the deprecated `indexed` makes no index
  description, and archived `NSKeyPathExpression`s lack a superclass in their list.
- Spotlight indexing and CloudKit mirroring, and the private classes for them and for stores over
  XPC, are missing.
