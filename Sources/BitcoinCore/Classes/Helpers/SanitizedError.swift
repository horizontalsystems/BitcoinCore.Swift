import Alamofire
import Foundation
import GRDB
import HsToolKit

/// A description of an error that is safe to write to a saved log: it never carries row contents,
/// SQL arguments, wrapped errors or other associated values.
public enum SanitizedError {
    /// Whether the error comes from the local database (GRDB / SQLite) rather than from the data being processed.
    public static func isStorageError(_ error: Error) -> Bool {
        error is DatabaseError || String(reflecting: type(of: error)).hasPrefix("GRDB.")
    }

    public static func description(of error: Error) -> String {
        if let databaseError = error as? DatabaseError {
            // `DatabaseError.description` includes the SQL and its arguments; the SQLite message does not
            return "DatabaseError(\(databaseError.extendedResultCode.rawValue)): \(databaseError.message ?? "no message")"
        }

        let typeName = String(reflecting: type(of: error))

        // a network response error: its HTTP status only, without the body
        if let responseError = error as? NetworkManager.ResponseError {
            return "\(typeName)(statusCode: \(responseError.statusCode.map { "\($0)" } ?? "nil"))"
        }

        // an Alamofire error: its case and HTTP status only; its description carries the request URL
        if let afError = error as? AFError {
            let caseName = Mirror(reflecting: afError).children.first?.label ?? "unknown"
            return "\(typeName).\(caseName)(statusCode: \(afError.responseCode.map { "\($0)" } ?? "nil"))"
        }

        // a URL loading error: its code only; its description carries the failing URL
        if let urlError = error as? URLError {
            return "\(typeName)(\(urlError.code.rawValue))"
        }

        // other GRDB errors (e.g. row decoding errors) describe the row they failed on
        if typeName.hasPrefix("GRDB.") {
            return typeName
        }

        // an enum error: its case name, without associated values
        let mirror = Mirror(reflecting: error)
        if mirror.displayStyle == .enum {
            if let caseName = mirror.children.first?.label {
                return "\(typeName).\(caseName)"
            }

            if !(error is CustomStringConvertible) {
                // a case without associated values prints as its name
                return "\(typeName).\(error)"
            }
        }

        // anything else: type name, plus domain and code for Foundation errors
        if type(of: error) is NSError.Type {
            let nsError = error as NSError
            return "\(typeName)(\(nsError.domain) \(nsError.code))"
        }

        return typeName
    }
}

public extension Logger {
    /// Logs and saves an error without its contents (row data, URLs, response bodies).
    func storageError(_ error: Error, context: [String]) {
        self.error(SanitizedError.description(of: error), context: context, save: true)
    }

    /// Logs an error without its contents; saves it only when it comes from local storage.
    func errorSavedIfStorage(_ error: Error, context: [String]) {
        self.error(SanitizedError.description(of: error), context: context, save: SanitizedError.isStorageError(error))
    }
}
