import Foundation

enum NativeInvoiceFile {
    static let maxBytes = 15 * 1_048_576
    static func format(_ bytes: Data, name: String) throws -> String {
        guard !bytes.isEmpty, bytes.count <= maxBytes else { throw NativeFailure("Use uma fatura de até 15 MB.") }
        if bytes.starts(with: Data("%PDF-".utf8)) { return "pdf" }
        let ext = (name as NSString).pathExtension.lowercased()
        if ["csv", "ofx"].contains(ext) { return ext }
        throw NativeFailure("Escolha uma fatura em PDF, CSV ou OFX.")
    }
}
