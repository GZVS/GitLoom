import Foundation

/// Typed failures raised when writing a rendered PDF report to disk.
public enum ReportExportError: Error, Equatable, LocalizedError, Sendable {
    case emptyPDFData
    case invalidDestinationURL(path: String)
    case parentDirectoryMissing(path: String)
    case parentDirectoryNotWritable(path: String)
    case destinationIsDirectory(path: String)
    case writeFailed(path: String, details: String)

    public var errorDescription: String? {
        switch self {
        case .emptyPDFData:
            return "Cannot export an empty PDF document."
        case .invalidDestinationURL(let path):
            return "Destination is not a valid local file path: \(path)"
        case .parentDirectoryMissing(let path):
            return "Destination folder does not exist: \(path)"
        case .parentDirectoryNotWritable(let path):
            return "Permission denied writing to folder: \(path)"
        case .destinationIsDirectory(let path):
            return "Destination path is a directory: \(path)"
        case .writeFailed(let path, let details):
            return "Failed to save PDF to \(path): \(details)"
        }
    }
}

/// Writes rendered PDF data atomically to disk, preserving any existing file on failure.
public struct ReportExporter: Sendable {
    public init() {}

    public static func writePDF(_ data: Data, to destinationURL: URL) throws {
        guard !data.isEmpty else {
            throw ReportExportError.emptyPDFData
        }
        guard destinationURL.isFileURL else {
            throw ReportExportError.invalidDestinationURL(path: destinationURL.absoluteString)
        }

        let fileManager = FileManager.default
        let standardizedURL = destinationURL.standardizedFileURL
        let parentURL = standardizedURL.deletingLastPathComponent()

        var isParentDir: ObjCBool = false
        guard fileManager.fileExists(atPath: parentURL.path, isDirectory: &isParentDir),
              isParentDir.boolValue else {
            throw ReportExportError.parentDirectoryMissing(path: parentURL.path)
        }

        guard fileManager.isWritableFile(atPath: parentURL.path) else {
            throw ReportExportError.parentDirectoryNotWritable(path: parentURL.path)
        }

        var isDestDir: ObjCBool = false
        if fileManager.fileExists(atPath: standardizedURL.path, isDirectory: &isDestDir),
           isDestDir.boolValue {
            throw ReportExportError.destinationIsDirectory(path: standardizedURL.path)
        }

        do {
            try data.write(to: standardizedURL, options: [.atomic])
        } catch {
            throw ReportExportError.writeFailed(
                path: standardizedURL.path,
                details: error.localizedDescription
            )
        }
    }
}
