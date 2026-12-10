import Foundation

enum OutputPolicy: Equatable {
    case adjacent
    case customDirectory
    case overwrite

    static func validatedCustomDirectory(path: String) throws -> URL {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw OutputDirectoryPathError.empty }
        let expanded = (trimmed as NSString).expandingTildeInPath
        guard expanded.hasPrefix("/") else { throw OutputDirectoryPathError.notAbsolute }
        let url = URL(fileURLWithPath: expanded, isDirectory: true).standardizedFileURL
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else {
            throw OutputDirectoryPathError.doesNotExist
        }
        guard isDirectory.boolValue else { throw OutputDirectoryPathError.notDirectory }
        guard FileManager.default.isWritableFile(atPath: url.path) else {
            throw OutputDirectoryPathError.notWritable
        }
        return url
    }

    func prepare(
        source: URL,
        customDirectory: URL? = nil,
        reservedFinalURLs: Set<URL> = [],
        namingSuffix: OutputNamingSuffix = .defaultValue
    ) throws -> PreparedOutput {
        var planner = OutputPlanner(
            policy: self,
            customDirectory: customDirectory,
            reservedFinalURLs: reservedFinalURLs,
            namingSuffix: namingSuffix
        )
        return try planner.prepare(source: source)
    }
}

enum OutputDirectoryPathError: LocalizedError, Equatable {
    case empty, notAbsolute, doesNotExist, notDirectory, notWritable

    var errorDescription: String? {
        switch self {
        case .empty: "请输入输出文件夹路径"
        case .notAbsolute: "请输入以 / 或 ~/ 开头的文件夹路径"
        case .doesNotExist: "文件夹不存在，请先创建或选择已有文件夹"
        case .notDirectory: "此路径是文件，请输入文件夹路径"
        case .notWritable: "此文件夹不可写入，请选择其他位置"
        }
    }
}

struct OutputNamingSuffix: Equatable {
    static let defaultValue = Self(validatedValue: "_pngcut")
    private static let maximumByteCount = 64
    private static let invalidCharacters = CharacterSet(charactersIn: "/\\:*?\"<>|")
        .union(.controlCharacters)
        .union(.newlines)

    let value: String

    init(_ input: String) throws {
        let trimmed = input.trimmingCharacters(in: .whitespaces)
        guard input.rangeOfCharacter(from: Self.invalidCharacters) == nil, !trimmed.hasSuffix(".") else {
            throw ValidationError.invalidCharacters
        }
        guard trimmed.utf8.count <= Self.maximumByteCount else {
            throw ValidationError.tooLong
        }
        self.init(validatedValue: trimmed)
    }

    private init(validatedValue: String) {
        self.value = validatedValue
    }

    enum ValidationError: LocalizedError {
        case invalidCharacters, tooLong

        var errorDescription: String? {
            switch self {
            case .invalidCharacters: "不能包含 / \\ : * ? \" < > | 或控制字符，也不能以点结尾"
            case .tooLong: "后缀最多 \(OutputNamingSuffix.maximumByteCount) 字节（约 21 个常用汉字）"
            }
        }
    }
}

struct OutputPlanner {
    private let policy: OutputPolicy
    private let customDirectory: URL?
    private let namingSuffix: OutputNamingSuffix
    private var reservedFinalURLs: Set<URL>
    private var folderDestinations: [String: URL] = [:]
    private var reservedFolderDestinationKeys: Set<String> = []

    init(
        policy: OutputPolicy,
        customDirectory: URL?,
        reservedFinalURLs: Set<URL>,
        namingSuffix: OutputNamingSuffix = .defaultValue
    ) {
        self.policy = policy
        self.customDirectory = customDirectory
        self.namingSuffix = namingSuffix
        self.reservedFinalURLs = reservedFinalURLs
    }

    var plannedFinalURLs: Set<URL> { reservedFinalURLs }

    mutating func prepare(
        source: URL,
        importedFolderRoot: URL? = nil
    ) throws -> PreparedOutput {
        let sourceURL = source.standardizedFileURL
        let finalURL: URL

        switch policy {
        case .adjacent:
            if let importedFolderRoot,
               let destination = try folderDestination(for: sourceURL, importedFolderRoot: importedFolderRoot) {
                finalURL = destination
            } else {
                finalURL = availableOutputURL(in: sourceURL.deletingLastPathComponent(), source: sourceURL)
            }
        case .customDirectory:
            guard let customDirectory else {
                throw OutputPolicyError.customDirectoryRequired
            }

            let directory = customDirectory.standardizedFileURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) else {
                throw OutputPolicyError.customDirectoryDoesNotExist(directory)
            }
            guard isDirectory.boolValue else {
                throw OutputPolicyError.customDestinationIsNotDirectory(directory)
            }
            finalURL = availableOutputURL(in: directory, source: sourceURL)
        case .overwrite:
            finalURL = sourceURL
        }

        let prepared = PreparedOutput(
            finalURL: finalURL,
            temporaryURL: temporarySibling(of: finalURL),
            allowsReplacingExistingFile: policy == .overwrite
        )
        reservedFinalURLs.insert(prepared.finalURL)
        return prepared
    }

    mutating func prepareGeneratedGIF(
        representativeSource: URL,
        outputFileName: String,
        importedFolderRoot: URL? = nil
    ) throws -> PreparedOutput {
        let sourceURL = representativeSource.standardizedFileURL
        let outputDirectory: URL

        switch policy {
        case .adjacent, .overwrite:
            if let importedFolderRoot,
               let destination = try folderDestination(for: sourceURL, importedFolderRoot: importedFolderRoot) {
                outputDirectory = destination.deletingLastPathComponent()
            } else {
                outputDirectory = sourceURL.deletingLastPathComponent()
            }
        case .customDirectory:
            guard let customDirectory else {
                throw OutputPolicyError.customDirectoryRequired
            }

            let directory = customDirectory.standardizedFileURL
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: directory.path, isDirectory: &isDirectory) else {
                throw OutputPolicyError.customDirectoryDoesNotExist(directory)
            }
            guard isDirectory.boolValue else {
                throw OutputPolicyError.customDestinationIsNotDirectory(directory)
            }
            outputDirectory = directory
        }

        let finalURL = availableGeneratedGIFURL(in: outputDirectory, outputFileName: outputFileName)
        let prepared = PreparedOutput(
            finalURL: finalURL,
            temporaryURL: temporarySibling(of: finalURL),
            allowsReplacingExistingFile: false
        )
        reservedFinalURLs.insert(prepared.finalURL)
        return prepared
    }

    private mutating func folderDestination(for source: URL, importedFolderRoot: URL) throws -> URL? {
        let root = importedFolderRoot.standardizedFileURL
        let rootComponents = root.pathComponents
        let sourceComponents = source.pathComponents
        guard sourceComponents.count > rootComponents.count,
              Array(sourceComponents.prefix(rootComponents.count)) == rootComponents else {
            return nil
        }

        let rootKey = destinationKey(for: root)
        let destinationRoot: URL
        if let existingDestination = folderDestinations[rootKey] {
            destinationRoot = existingDestination
        } else {
            let folderSuffix = policy == .overwrite ? OutputNamingSuffix.defaultValue : namingSuffix
            destinationRoot = availableFolderURL(
                beside: root,
                name: root.lastPathComponent + folderSuffix.value
            )
            folderDestinations[rootKey] = destinationRoot
            reservedFolderDestinationKeys.insert(destinationKey(for: destinationRoot))
        }

        return sourceComponents.dropFirst(rootComponents.count).reduce(destinationRoot) { partialResult, component in
            partialResult.appendingPathComponent(component)
        }
    }

    private func availableOutputURL(
        in directory: URL,
        source: URL
    ) -> URL {
        let reservedDestinationKeys = Set(reservedFinalURLs.map(destinationKey(for:)))
        let baseName = source.deletingPathExtension().lastPathComponent + namingSuffix.value
        let sourceKey = destinationKey(for: source)
        let sourceExtension = source.pathExtension.lowercased()
        var suffix = 1

        while true {
            let filename = suffix == 1
                ? "\(baseName).\(sourceExtension)"
                : "\(baseName)-\(suffix).\(sourceExtension)"
            let candidate = directory.appendingPathComponent(filename).standardizedFileURL
            let candidateKey = destinationKey(for: candidate)
            if candidateKey != sourceKey,
               !reservedDestinationKeys.contains(candidateKey),
               !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }

    private func availableGeneratedGIFURL(
        in directory: URL,
        outputFileName: String
    ) -> URL {
        let filename = (outputFileName as NSString).lastPathComponent
        let extensionName = (filename as NSString).pathExtension
        let baseName = (filename as NSString).deletingPathExtension
        let reservedDestinationKeys = Set(reservedFinalURLs.map(destinationKey(for:)))
        var suffix = 1

        while true {
            let candidateName: String
            if suffix == 1 {
                candidateName = filename
            } else if extensionName.isEmpty {
                candidateName = "\(baseName)-\(suffix)"
            } else {
                candidateName = "\(baseName)-\(suffix).\(extensionName)"
            }
            let candidate = directory.appendingPathComponent(candidateName).standardizedFileURL
            if !reservedDestinationKeys.contains(destinationKey(for: candidate)), !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }

    private func availableFolderURL(beside root: URL, name: String) -> URL {
        let parentDirectory = root.deletingLastPathComponent()
        let sourceKey = destinationKey(for: root)
        var suffix = 1

        while true {
            let folderName = suffix == 1 ? name : "\(name)-\(suffix)"
            let candidate = parentDirectory.appendingPathComponent(folderName, isDirectory: true).standardizedFileURL
            let candidateKey = destinationKey(for: candidate)
            let hasReservedOutputInside = reservedFinalURLs.contains { output in
                output.path.lowercased().hasPrefix("\(candidate.path.lowercased())/")
            }
            if candidateKey != sourceKey,
               !reservedFolderDestinationKeys.contains(candidateKey),
               !hasReservedOutputInside,
               !FileManager.default.fileExists(atPath: candidate.path) {
                return candidate
            }
            suffix += 1
        }
    }

    /// Destination volumes are commonly case-insensitive APFS. Reserving with
    /// a case-folded path avoids planning two outputs for the same file.
    private func destinationKey(for url: URL) -> String {
        url.standardizedFileURL.path.lowercased()
    }

    private func temporarySibling(of finalURL: URL) -> URL {
        let fileExtension = finalURL.pathExtension.lowercased()
        let temporaryName = ".pngcut-\(UUID().uuidString).tmp.\(fileExtension)"
        return finalURL.deletingLastPathComponent().appendingPathComponent(temporaryName)
    }
}

enum OutputPolicyError: Error, Equatable {
    case customDirectoryRequired
    case customDirectoryDoesNotExist(URL)
    case customDestinationIsNotDirectory(URL)
    case destinationAlreadyExists(URL)
}

struct PreparedOutput: Equatable {
    let finalURL: URL
    let temporaryURL: URL
    let allowsReplacingExistingFile: Bool

    init(
        finalURL: URL,
        temporaryURL: URL,
        allowsReplacingExistingFile: Bool = true
    ) {
        self.finalURL = finalURL.standardizedFileURL
        self.temporaryURL = temporaryURL.standardizedFileURL
        self.allowsReplacingExistingFile = allowsReplacingExistingFile
    }

    func commit(using fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(
            at: finalURL.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        if fileManager.fileExists(atPath: finalURL.path) {
            guard allowsReplacingExistingFile else {
                throw OutputPolicyError.destinationAlreadyExists(finalURL)
            }
            _ = try fileManager.replaceItemAt(finalURL, withItemAt: temporaryURL)
        } else {
            try fileManager.moveItem(at: temporaryURL, to: finalURL)
        }
    }
}
