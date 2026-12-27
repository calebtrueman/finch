// SPDX-License-Identifier: MIT OR Apache-2.0
//
// A document app (DocumentGroup) for swiftui-document-app-test: plain text files, edited and
// saved. What its editor is given is printed as it changes.

import SwiftUI
import UniformTypeIdentifiers

struct Note: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    var text: String

    init(text: String) { self.text = text }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        text = String(decoding: data, as: UTF8.self)
        print("read \(configuration.contentType.identifier) \(text)")
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        print("write \(configuration.contentType.identifier) \(text)")
        return FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}

/// A document that is an object, and only viewed.
final class Tally: ReferenceFileDocument {
    static var readableContentTypes: [UTType] { [.json] }
    @Published var count: Int

    init(configuration: ReadConfiguration) throws {
        count = try JSONDecoder().decode(Int.self, from: configuration.file.regularFileContents ?? Data())
    }

    func snapshot(contentType: UTType) throws -> Int { count }

    func fileWrapper(snapshot: Int, configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: try JSONEncoder().encode(snapshot))
    }
}

struct Editor: View {
    @Binding var note: Note
    var url: URL?
    var isEditable: Bool
    @Environment(\.newDocument) private var newDocument
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        VStack(spacing: 0) {
            Text(note.text).frame(width: 300, height: 40)
            Button("Append") { note.text += "+" }.frame(width: 300, height: 40)
            Button("Copy") { newDocument(Note(text: "copy of " + note.text)) }.frame(width: 300, height: 40)
            Button("Undo") { undoManager?.undo() }.frame(width: 300, height: 40)
            Button("Redo") { undoManager?.redo() }.frame(width: 300, height: 40)
        }
        .onChange(of: note.text, initial: true) { _, text in
            print("text \(text), file \(url?.lastPathComponent ?? "none"), editable \(isEditable)")
        }
        .onChange(of: url) { _, url in print("file \(url?.lastPathComponent ?? "none")") }
    }
}

@main
struct Notes: App {
    init() { setvbuf(stdout, nil, _IOLBF, 0) }

    var body: some Scene {
        DocumentGroup(newDocument: Note(text: "new")) { file in
            Editor(note: file.$document, url: file.fileURL, isEditable: file.isEditable)
        }
        DocumentGroup(viewing: Tally.self) { file in
            Text("\(file.document.count)").frame(width: 200, height: 100)
                .onAppear { print("count \(file.document.count), file \(file.fileURL?.lastPathComponent ?? "none"), editable \(file.isEditable)") }
        }
    }
}
