// SPDX-License-Identifier: MIT OR Apache-2.0
//
// Models: what the @Model macro's classes keep their properties in. A model's values and the models
// it is related to are in one state, which the backing data of its class and superclasses share, and
// which its context (Context.swift) registers, loads from the store and saves.

import Foundation
import Observation

public protocol PersistentModel: AnyObject, Observable, Hashable, Identifiable, SendableMetatype {
    init(backingData: any BackingData<Self>)
    var persistentBackingData: any BackingData<Self> { get set }
    static var schemaMetadata: [Schema.PropertyMetadata] { get }
    associatedtype Root: PersistentModel = Self
}

public protocol RelationshipCollection {
    associatedtype PersistentElement: PersistentModel
}

extension Array: RelationshipCollection where Element: PersistentModel {
    public typealias PersistentElement = Element
}

extension Optional: RelationshipCollection where Wrapped: Sequence, Wrapped.Element: PersistentModel {
    public typealias PersistentElement = Wrapped.Element
}

public protocol BackingData<Model> {
    associatedtype Model: PersistentModel
    init(for modelType: Model.Type)
    var persistentModelID: PersistentIdentifier? { get set }
    var metadata: Any { get }
    @_disfavoredOverload func getValue<Value>(forKey: KeyPath<Model, Value>) -> Value where Value: Decodable
    func getValue<Value>(forKey: KeyPath<Model, Value>) -> Value where Value: PersistentModel
    func getValue<Value>(forKey: KeyPath<Model, Value?>) -> Value? where Value: PersistentModel
    func getValue<Value, OtherModel>(forKey: KeyPath<Model, Value>) -> Value where Value: RelationshipCollection, OtherModel == Value.PersistentElement
    func getValue<Value, OtherModel>(forKey: KeyPath<Model, Value>) -> Value where Value: Decodable, Value: RelationshipCollection, OtherModel == Value.PersistentElement
    func getTransformableValue<Value>(forKey: KeyPath<Model, Value>) -> Value
    @_disfavoredOverload func setValue<Value>(forKey: KeyPath<Model, Value>, to newValue: Value) where Value: Encodable
    func setValue<Value>(forKey: KeyPath<Model, Value>, to newValue: Value) where Value: PersistentModel
    func setValue<Value>(forKey: KeyPath<Model, Value?>, to newValue: Value?) where Value: PersistentModel
    func setValue<Value, OtherModel>(forKey: KeyPath<Model, Value>, to newValue: Value) where Value: RelationshipCollection, OtherModel == Value.PersistentElement
    func setValue<Value, OtherModel>(forKey: KeyPath<Model, Value>, to newValue: Value) where Value: Encodable, Value: RelationshipCollection, OtherModel == Value.PersistentElement
    func setTransformableValue<Value>(forKey: KeyPath<Model, Value>, to newValue: Value)
}

extension BackingData {
    public func _generateCurrentClassBackingData<CurrentClass>() -> any BackingData<CurrentClass> where CurrentClass: PersistentModel {
        guard let state = (self as? any _StateHolder)?.state else { return _ModelBackingData<CurrentClass>(for: CurrentClass.self) }
        return _ModelBackingData<CurrentClass>(state)
    }

    public func _superClassBackingData<SuperClass>(of givenType: any PersistentModel.Type) -> any BackingData<SuperClass> where SuperClass: PersistentModel {
        guard let state = (self as? any _StateHolder)?.state else { return _ModelBackingData<SuperClass>(for: SuperClass.self) }
        return _ModelBackingData<SuperClass>(state)
    }
}

// MARK: - A model's state

/// Another model that one is related to. The model itself is kept until a context has it.
struct _Link {
    let state: _ModelState
    let held: (any PersistentModel)?
}

final class _ModelState: @unchecked Sendable {
    enum Phase { case alone, inserted, registered, deleted, gone }

    /// All that changes, and is given back by an undo or a rollback.
    struct Contents {
        var phase = Phase.alone
        var values: [String: Any] = [:]
        var links: [String: [_Link]] = [:]
        var changed: Set<String> = []
        var isPending: Bool { phase == .inserted || phase == .deleted || phase == .registered && !changed.isEmpty }
    }

    var type: any PersistentModel.Type
    var id: PersistentIdentifier
    var contents = Contents()
    /// What it had when it was last loaded or saved.
    var saved = Contents()
    weak var context: ModelContext?
    /// The model, which its context keeps while there is something to save.
    private weak var made: AnyObject?
    var pendingModel: AnyObject?
    var isJoined = false
    var isLoaded = true
    /// Tells the models it is related to in the store, when they are asked for.
    var related: ((String) -> [PersistentIdentifier])?
    /// Its place among what there is to save, and how often it was saved.
    var order = 0
    var saves = 0

    init(_ type: any PersistentModel.Type, id: PersistentIdentifier? = nil) {
        self.type = type
        self.id = id ?? PersistentIdentifier(temporary: _entityName(type))
    }

    var entityName: String { _entityName(type) }

    private func make<M: PersistentModel>(_ type: M.Type) -> any PersistentModel { M(backingData: _ModelBackingData<M>(self)) }

    var model: any PersistentModel {
        if let made = made as? any PersistentModel { return made }
        let kind = type, model = make(kind)
        isJoined = true
        made = model
        if contents.isPending { pendingModel = model }
        ownContext()
        return model
    }

    /// A model keeps its context, which only has the model for as long as others do.
    func ownContext() {
        func own<M: PersistentModel>(_ model: M) { (model.persistentBackingData as? any _StateHolder)?.owner = context }
        if let made = made as? any PersistentModel { own(made) }
    }

    var hasModel: Bool { made != nil }

    func adopt(_ model: any PersistentModel) { if made !== model { made = model } }

    var relationships: [Schema.Relationship] { _TypeSchema.of(type).relationships }

    /// (a link back doesn't keep the model: the one that was asked for does)
    func link(isBack: Bool = false) -> _Link { _Link(state: self, held: context == nil && !isBack ? made as? any PersistentModel : nil) }

    func links(_ name: String) -> [_Link] {
        load()
        // (a model that is only related to one that was deleted isn't told, but has it no more)
        if let links = contents.links[name] { return links.filter { $0.state.contents.phase != .gone } }
        guard let related, let context else { return [] }
        let links = related(name).map { _Link(state: context.state(for: $0), held: nil) }
        contents.links[name] = links
        if saved.links[name] == nil { saved.links[name] = links }
        return links
    }

    /// Has the store tell what it is related to, when it is asked for something that isn't known here.
    func asksStore() {
        related = { [unowned self] name in
            guard let context, let snapshot = try? context.container.store(for: id)?.load(id, type, context.editingState) else { return [] }
            return snapshot.related(name)
        }
    }

    func forgetLinks() {
        (contents.links, saved.links) = ([:], [:])
        asksStore()
    }

    func load() {
        guard !isLoaded else { return }
        isLoaded = true
        context?.load(self)
    }

    func value(_ name: String) -> Any? {
        load()
        return contents.values[name]
    }

    /// Before something of it changes: what it had until now is what an undo goes back to.
    func willChange(_ name: String?) {
        context?.willChange(self)
        if let name { contents.changed.insert(name) }
    }

    func set(_ name: String, _ value: Any) {
        load()
        willChange(name)
        contents.values[name] = value
        context?.didChange(self)
    }

    /// Tells what observes the model that properties of it are others now. Each of its classes has a
    /// registrar for its own.
    func notify(_ names: some Collection<String>) {
        guard !names.isEmpty, let model = made as? any PersistentModel else { return }
        var mirror: Mirror? = Mirror(reflecting: model), type: (any PersistentModel.Type)? = Swift.type(of: model)
        while let level = mirror, let each = type {
            if let registrar = level.children.first(where: { $0.label == "_$observationRegistrar" })?.value as? ObservationRegistrar {
                func tell<M: PersistentModel>(_ type: M.Type) {
                    for name in names {
                        guard let path = _ModelTypes.path(of: name, in: type), let model = model as? M else { continue }
                        func change<V>(_ type: V.Type) {
                            if let path = path as? KeyPath<M, V> { registrar.withMutation(of: model, keyPath: path) {} }
                        }
                        _openExistential(Swift.type(of: path).valueType, do: change)
                    }
                }
                tell(each)
            }
            (mirror, type) = (level.superclassMirror, _ModelTypes.superclass(of: each))
        }
    }
}

/// What a class and its superclasses describe, once made into attributes and relationships.
final class _TypeSchema {
    private static let known = _Guarded([ObjectIdentifier: _TypeSchema]())
    let attributes: [Schema.Attribute]
    let relationships: [Schema.Relationship]
    let relationshipsByName: [String: Schema.Relationship]
    let defaults: [String: Any]
    let names: Set<String>

    private init(_ type: any PersistentModel.Type) {
        let entity = _ModelTypes.entities(for: [type]).entities.first { $0.name == _entityName(type) }!
        attributes = entity.storedProperties.compactMap { $0 as? Schema.Attribute }
        relationships = entity.storedProperties.compactMap { $0 as? Schema.Relationship }
        relationshipsByName = entity.relationshipsByName
        defaults = attributes.reduce(into: [:]) { $0[$1.name] = $1.defaultValue }
        names = Set(entity.storedPropertiesByName.keys)
    }

    static func of(_ type: any PersistentModel.Type) -> _TypeSchema {
        if let found = known({ $0[ObjectIdentifier(type)] }) { return found }
        let made = _TypeSchema(type)
        known { $0[ObjectIdentifier(type)] = made }
        return made
    }
}

private func child<T>(_ name: String, of model: any PersistentModel, as type: T.Type) -> [T] {
    var found: [T] = [], mirror: Mirror? = Mirror(reflecting: model)
    while let each = mirror {
        found += each.children.compactMap { $0.label == name ? $0.value as? T : nil }
        mirror = each.superclassMirror
    }
    return found
}

/// The state of a model. A model that its own initializer made has backing data for each of its
/// classes, the values of each class in its own: they are put together the first time.
func _state<M: PersistentModel>(of model: M) -> _ModelState? {
    guard let holder = model.persistentBackingData as? any _StateHolder else { return nil }
    let state = holder.state
    guard !state.isJoined else { return state }
    state.isJoined = true
    let type = Swift.type(of: model as any PersistentModel)
    if type != state.type || _ModelTypes.superclass(of: type) != nil {
        state.type = type
        if state.contents.phase == .alone { state.id = PersistentIdentifier(temporary: _entityName(type)) }
        for other in child("_$backingData", of: model, as: (any _StateHolder).self) where other.state !== state {
            state.contents.values.merge(other.state.contents.values) { _, new in new }
            state.contents.links.merge(other.state.contents.links) { _, new in new }
            other.state = state
        }
    }
    state.adopt(model)
    return state
}

protocol _StateHolder: AnyObject {
    var state: _ModelState { get set }
    var owner: ModelContext? { get set }
}

// MARK: - Backing data

final class _ModelBackingData<Model: PersistentModel>: BackingData, _StateHolder, @unchecked Sendable {
    var state: _ModelState
    var owner: ModelContext?

    init(_ state: _ModelState) { self.state = state }
    init(for modelType: Model.Type) { state = _ModelState(modelType) }

    var persistentModelID: PersistentIdentifier? {
        get { state.id }
        set { if let newValue { state.id = newValue } }
    }

    var metadata: Any { Model.schemaMetadata }

    private func name(_ path: AnyKeyPath) -> String {
        guard let name = _ModelTypes.name(of: path, in: Model.self) else { fatalError("\(path) isn't a persisted property of \(Model.self)") }
        return name
    }

    private func attribute<Value>(_ path: AnyKeyPath) -> Value {
        let name = name(path)
        if let value = state.value(name) { return value as! Value }
        if state.contents.phase == .gone, !state.isLoaded { fatalError("This model instance was invalidated because its backing data could no longer be found the store. \(state.id)") }
        if let value = _TypeSchema.of(state.type).defaults[name], let value = _typed(value, Value.self) { return value }
        if let value = _typed(nil, Value.self) { return value }
        fatalError("\(Model.self).\(name) has no value")
    }

    private func models(_ path: AnyKeyPath) -> [any PersistentModel] {
        state.links(name(path)).map(\.state.model)
    }

    private func link(_ path: AnyKeyPath, _ models: [any PersistentModel]) {
        state.link(name(path), to: models.compactMap { model in
            func state<M: PersistentModel>(_ model: M) -> _ModelState? { _state(of: model) }
            return state(model)
        })
    }

    func getValue<Value>(forKey key: KeyPath<Model, Value>) -> Value where Value: Decodable { attribute(key) }

    func getValue<Value>(forKey key: KeyPath<Model, Value>) -> Value where Value: PersistentModel {
        guard let model = models(key).first as? Value else { fatalError("\(Model.self).\(name(key)) has no value") }
        return model
    }

    func getValue<Value>(forKey key: KeyPath<Model, Value?>) -> Value? where Value: PersistentModel { models(key).first as? Value }

    private func collection<Value: RelationshipCollection>(_ key: KeyPath<Model, Value>) -> Value {
        models(key).compactMap { $0 as? Value.PersistentElement } as! Value
    }

    func getValue<Value, OtherModel>(forKey key: KeyPath<Model, Value>) -> Value where Value: RelationshipCollection, OtherModel == Value.PersistentElement { collection(key) }
    func getValue<Value, OtherModel>(forKey key: KeyPath<Model, Value>) -> Value
        where Value: Decodable, Value: RelationshipCollection, OtherModel == Value.PersistentElement { collection(key) }

    func getTransformableValue<Value>(forKey key: KeyPath<Model, Value>) -> Value { attribute(key) }

    func setValue<Value>(forKey key: KeyPath<Model, Value>, to newValue: Value) where Value: Encodable { state.set(name(key), newValue) }
    func setValue<Value>(forKey key: KeyPath<Model, Value>, to newValue: Value) where Value: PersistentModel { link(key, [newValue]) }
    func setValue<Value>(forKey key: KeyPath<Model, Value?>, to newValue: Value?) where Value: PersistentModel { link(key, newValue.map { [$0] } ?? []) }

    private func elements(_ value: Any) -> [any PersistentModel] {
        guard let value = _flat(value) else { return [] }
        return (value as? [any PersistentModel]) ?? (value as? any Sequence).map { $0.compactMap { $0 as? any PersistentModel } } ?? []
    }

    func setValue<Value, OtherModel>(forKey key: KeyPath<Model, Value>, to newValue: Value) where Value: RelationshipCollection, OtherModel == Value.PersistentElement { link(key, elements(newValue)) }
    func setValue<Value, OtherModel>(forKey key: KeyPath<Model, Value>, to newValue: Value)
        where Value: Encodable, Value: RelationshipCollection, OtherModel == Value.PersistentElement { link(key, elements(newValue)) }

    func setTransformableValue<Value>(forKey key: KeyPath<Model, Value>, to newValue: Value) { state.set(name(key), newValue) }
}

// MARK: - Relationships

extension _ModelState {
    /// Relates the model to others, and them to it where there is a relationship back.
    func link(_ name: String, to others: [_ModelState]) {
        var seen = Set<ObjectIdentifier>()
        let others = others.filter { seen.insert(ObjectIdentifier($0)).inserted }
        // a model that is related to one in a context is in it too
        if context == nil, contents.phase == .alone, let context = others.lazy.compactMap(\.context).first { context.insert(self) }
        let old = links(name).map(\.state)
        guard !old.elementsEqual(others, by: ===) else {
            if contents.links[name] == nil { contents.links[name] = [] }
            return
        }
        willChange(name)
        if let context { for other in others where other.context == nil { context.insert(other) } }
        contents.links[name] = others.map { $0.link() }
        if let inverse = _TypeSchema.of(type).relationshipsByName[name]?.inverseName {
            for gone in old where !others.contains(where: { $0 === gone }) { gone.unlink(inverse, from: self) }
            for new in others where !old.contains(where: { $0 === new }) { new.linkBack(inverse, to: self, name) }
        }
        context?.didChange(self)
    }

    /// Takes one model out of a relationship, without telling it.
    func unlink(_ name: String, from other: _ModelState) {
        let links = links(name)
        guard links.contains(where: { $0.state === other }) else { return }
        willChange(name)
        contents.links[name] = links.filter { $0.state !== other }
        context?.didChange(self)
        notify([name])
    }

    fileprivate func linkBack(_ name: String, to other: _ModelState, _ back: String) {
        let links = links(name)
        guard !links.contains(where: { $0.state === other }) else { return }
        let isMany = _TypeSchema.of(type).relationshipsByName[name].map { !$0.isToOneRelationship } ?? false
        willChange(name)
        // the one it was related to until now isn't any more
        if !isMany { for old in links { old.state.unlink(back, from: self) } }
        contents.links[name] = (isMany ? links : []) + [other.link(isBack: true)]
        context?.didChange(self)
        notify([name])
    }

    /// What it was related to before it was in a context is in the context too.
    func joinLinks() {
        for (name, links) in contents.links {
            for link in links where link.state.context == nil { context?.insert(link.state) }
            contents.links[name] = links.map { _Link(state: $0.state, held: nil) }
        }
    }
}

// MARK: - What every model has

extension PersistentModel {
    public static func createBackingData<P>() -> some BackingData<P> where P: PersistentModel { _ModelBackingData<P>(for: P.self) }

    /// The backing data that has the values of all of the model's classes.
    private var backing: any BackingData<Self> {
        _ = _state(of: self)
        return persistentBackingData
    }

    @_disfavoredOverload public func getValue<Value>(forKey: KeyPath<Self, Value>) -> Value where Value: Decodable { backing.getValue(forKey: forKey) }
    public func getValue<Value>(forKey: KeyPath<Self, Value>) -> Value where Value: PersistentModel { backing.getValue(forKey: forKey) }
    public func getValue<Value>(forKey: KeyPath<Self, Value?>) -> Value? where Value: PersistentModel { backing.getValue(forKey: forKey) }
    public func getValue<Value, OtherModel>(forKey: KeyPath<Self, Value>) -> Value
        where Value: RelationshipCollection, OtherModel == Value.PersistentElement { backing.getValue(forKey: forKey) }
    public func getValue<Value, OtherModel>(forKey: KeyPath<Self, Value>) -> Value
        where Value: Decodable, Value: RelationshipCollection, OtherModel == Value.PersistentElement { backing.getValue(forKey: forKey) }
    public func getTransformableValue<Value>(forKey: KeyPath<Self, Value>) -> Value { backing.getTransformableValue(forKey: forKey) }

    @_disfavoredOverload public func setValue<Value>(forKey: KeyPath<Self, Value>, to newValue: Value) where Value: Encodable { backing.setValue(forKey: forKey, to: newValue) }
    public func setValue<Value>(forKey: KeyPath<Self, Value>, to newValue: Value) where Value: PersistentModel { backing.setValue(forKey: forKey, to: newValue) }
    public func setValue<Value>(forKey: KeyPath<Self, Value?>, to newValue: Value?) where Value: PersistentModel { backing.setValue(forKey: forKey, to: newValue) }
    public func setValue<Value, OtherModel>(forKey: KeyPath<Self, Value>, to newValue: Value)
        where Value: RelationshipCollection, OtherModel == Value.PersistentElement { backing.setValue(forKey: forKey, to: newValue) }
    public func setValue<Value, OtherModel>(forKey: KeyPath<Self, Value>, to newValue: Value)
        where Value: Encodable, Value: RelationshipCollection, OtherModel == Value.PersistentElement { backing.setValue(forKey: forKey, to: newValue) }
    public func setTransformableValue<Value>(forKey: KeyPath<Self, Value>, to newValue: Value) { backing.setTransformableValue(forKey: forKey, to: newValue) }

    public var modelContext: ModelContext? { _state(of: self)?.context }

    public var persistentModelID: PersistentIdentifier {
        _state(of: self)?.id ?? persistentBackingData.persistentModelID ?? PersistentIdentifier(temporary: _entityName(Self.self))
    }

    public var id: PersistentIdentifier { persistentModelID }
    public var hasChanges: Bool { _state(of: self)?.contents.isPending ?? false }
    public var isDeleted: Bool { _state(of: self)?.contents.phase == .deleted }

    public static func == (lhs: Self, rhs: Self) -> Bool { lhs === rhs }
    public func hash(into hasher: inout Hasher) { hasher.combine(persistentModelID) }
}
