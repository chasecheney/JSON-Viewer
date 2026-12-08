import JSONCore
import SwiftUI
import UniformTypeIdentifiers

/// A JSON file opened for viewing. Invalid JSON still opens, so the error can be shown in context.
struct JSONDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]

    let data: Data
    let text: String
    let result: Result<JSONValue, JSONParseError>

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadCorruptFile)
        }
        self.init(data: data)
    }

    init(data: Data) {
        self.data = data
        self.text = JSONText.decode(data)
        do {
            result = .success(try JSONParser.parse(text))
        } catch let error as JSONParseError {
            result = .failure(error)
        } catch {
            result = .failure(JSONParseError(message: error.localizedDescription, line: 1, column: 1))
        }
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}
