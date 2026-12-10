import XCTest
@testable import PngCut

final class OutputPolicyTests: XCTestCase {
    private var directory: URL!
    private var source: URL!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("PngCut-OutputPolicyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        source = directory.appendingPathComponent("banner.png")
        try Data("source".utf8).write(to: source)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: directory)
    }

    func testAdjacentOutputAddsPngcutSuffix() throws {
        let prepared = try OutputPolicy.adjacent.prepare(source: source)

        XCTAssertEqual(prepared.finalURL, directory.appendingPathComponent("banner_pngcut.png"))
    }

    func testCustomSuffixIsAppendedBeforeTheExtensionAndCollisionNumber() throws {
        let suffix = try OutputNamingSuffix("  _小 图  ")
        let existing = directory.appendingPathComponent("banner_小 图.png")
        try Data("existing".utf8).write(to: existing)

        let adjacent = try OutputPolicy.adjacent.prepare(source: source, namingSuffix: suffix)
        XCTAssertEqual(adjacent.finalURL, directory.appendingPathComponent("banner_小 图-2.png"))
        let output = directory.appendingPathComponent("output", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        let custom = try OutputPolicy.customDirectory.prepare(
            source: source, customDirectory: output, namingSuffix: suffix
        )
        XCTAssertEqual(custom.finalURL, output.appendingPathComponent("banner_小 图.png"))
    }

    func testEmptySuffixAvoidsTheOriginalFileAndOtherReservedNames() throws {
        var planner = OutputPlanner(policy: .adjacent, customDirectory: nil, reservedFinalURLs: [],
                                    namingSuffix: try OutputNamingSuffix(""))
        let first = try planner.prepare(source: source)
        let second = try planner.prepare(source: source)
        XCTAssertEqual(first.finalURL, directory.appendingPathComponent("banner-2.png"))
        XCTAssertEqual(second.finalURL, directory.appendingPathComponent("banner-3.png"))
        XCTAssertFalse(first.allowsReplacingExistingFile)
    }

    func testFolderImportAppliesSuffixOnlyToTheSharedOuterDirectory() throws {
        let root = directory.appendingPathComponent("project", isDirectory: true)
        let nested = root.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        var planner = OutputPlanner(policy: .adjacent, customDirectory: nil, reservedFinalURLs: [],
                                    namingSuffix: try OutputNamingSuffix("_small"))
        let photo = try planner.prepare(source: nested.appendingPathComponent("photo.JPG"), importedFolderRoot: root)
        let gif = try planner.prepareGeneratedGIF(
            representativeSource: nested.appendingPathComponent("frame01.png"),
            outputFileName: "walk.gif", importedFolderRoot: root
        )
        XCTAssertEqual(photo.finalURL.path, directory.appendingPathComponent("project_small/nested/photo.JPG").path)
        XCTAssertEqual(gif.finalURL.path, directory.appendingPathComponent("project_small/nested/walk.gif").path)

        var emptyPlanner = OutputPlanner(policy: .adjacent, customDirectory: nil, reservedFinalURLs: [],
                                         namingSuffix: try OutputNamingSuffix(""))
        let empty = try emptyPlanner.prepare(
            source: nested.appendingPathComponent("photo.JPG"), importedFolderRoot: root
        )
        XCTAssertEqual(empty.finalURL.path, directory.appendingPathComponent("project-2/nested/photo.JPG").path)
        XCTAssertFalse(empty.allowsReplacingExistingFile)
    }

    func testOverwriteIgnoresCustomSuffixForBothFilesAndSequenceOutputDirectories() throws {
        let root = directory.appendingPathComponent("sequence", isDirectory: true)
        let frame = root.appendingPathComponent("frame01.png")
        var planner = OutputPlanner(policy: .overwrite, customDirectory: nil, reservedFinalURLs: [],
                                    namingSuffix: try OutputNamingSuffix("_small"))
        let photo = try planner.prepare(source: source)
        let gif = try planner.prepareGeneratedGIF(
            representativeSource: frame, outputFileName: "walk.gif", importedFolderRoot: root
        )
        XCTAssertEqual(photo.finalURL, source)
        XCTAssertEqual(gif.finalURL.path, directory.appendingPathComponent("sequence_pngcut/walk.gif").path)
        XCTAssertFalse(gif.allowsReplacingExistingFile)
    }

    func testSuffixRejectsUnsafeComponentsAndCapsUTF8Length() throws {
        for input in ["/small", "small\\file", ":small", "\nsmall", "small\u{0}", "small.", String(repeating: "图", count: 22)] {
            XCTAssertThrowsError(try OutputNamingSuffix(input), "Unexpectedly accepted \(input.debugDescription)")
        }
        XCTAssertEqual(try OutputNamingSuffix("   ").value, "")
        let limit = "_" + String(repeating: "图", count: 21)
        XCTAssertEqual(try OutputNamingSuffix(limit).value, limit)
    }

    func testLongValidOutputNameCanStillBeWrittenThroughTemporaryFile() throws {
        let longName = String(repeating: "x", count: 235)
        let source = directory.appendingPathComponent("\(longName).png")
        let prepared = try OutputPolicy.adjacent.prepare(source: source, namingSuffix: OutputNamingSuffix("_small"))
        let bytes = Data("optimized".utf8)
        try bytes.write(to: prepared.temporaryURL)
        try prepared.commit()

        XCTAssertEqual(prepared.finalURL.lastPathComponent, "\(longName)_small.png")
        XCTAssertEqual(try Data(contentsOf: prepared.finalURL), bytes)
    }

    func testTypedOutputPathAcceptsSpacesAndChineseFolderNames() throws {
        let output = directory.appendingPathComponent("压缩 图片", isDirectory: true)
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: false)
        let resolved = try OutputPolicy.validatedCustomDirectory(path: "  \(output.path)\n")
        XCTAssertEqual(resolved, output.standardizedFileURL)
        let prepared = try OutputPolicy.customDirectory.prepare(source: source, customDirectory: resolved)
        XCTAssertEqual(prepared.finalURL.deletingLastPathComponent(), output.standardizedFileURL)
    }

    func testTypedOutputPathExpandsHomeDirectory() throws {
        let resolved = try OutputPolicy.validatedCustomDirectory(path: "~/")
        XCTAssertEqual(resolved, FileManager.default.homeDirectoryForCurrentUser.standardizedFileURL)
    }

    func testTypedOutputPathRejectsInvalidDestinationsWithoutCreatingThem() {
        let missing = directory.appendingPathComponent("not-created").path
        for (path, expected) in [
            ("  ", OutputDirectoryPathError.empty),
            ("relative/folder", .notAbsolute),
            (missing, .doesNotExist),
            (source.path, .notDirectory)
        ] {
            XCTAssertThrowsError(try OutputPolicy.validatedCustomDirectory(path: path)) { error in
                XCTAssertEqual(error as? OutputDirectoryPathError, expected)
            }
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: missing))
    }

    func testAdjacentJPEGOutputPreservesNormalizedExtensionForFinalAndTemporaryFiles() throws {
        let jpegSource = directory.appendingPathComponent("photo.JPEG")
        try Data("source".utf8).write(to: jpegSource)

        let prepared = try OutputPolicy.adjacent.prepare(source: jpegSource)

        XCTAssertEqual(prepared.finalURL, directory.appendingPathComponent("photo_pngcut.jpeg"))
        XCTAssertEqual(prepared.temporaryURL.pathExtension, "jpeg")
    }

    func testCustomOutputRequiresExistingDirectory() throws {
        let missingDirectory = directory.appendingPathComponent("missing", isDirectory: true)

        XCTAssertThrowsError(try OutputPolicy.customDirectory.prepare(source: source, customDirectory: nil)) { error in
            XCTAssertEqual(error as? OutputPolicyError, .customDirectoryRequired)
        }
        XCTAssertThrowsError(try OutputPolicy.customDirectory.prepare(source: source, customDirectory: missingDirectory)) { error in
            XCTAssertEqual(error as? OutputPolicyError, .customDirectoryDoesNotExist(missingDirectory.standardizedFileURL))
        }
    }

    func testCustomOutputUsesAnExistingDirectory() throws {
        let customDirectory = directory.appendingPathComponent("output", isDirectory: true)
        try FileManager.default.createDirectory(at: customDirectory, withIntermediateDirectories: true)

        let prepared = try OutputPolicy.customDirectory.prepare(source: source, customDirectory: customDirectory)

        XCTAssertEqual(prepared.finalURL, customDirectory.appendingPathComponent("banner_pngcut.png"))
    }

    func testCustomOutputAvoidsAnExistingPngcutFile() throws {
        let customDirectory = directory.appendingPathComponent("output", isDirectory: true)
        try FileManager.default.createDirectory(at: customDirectory, withIntermediateDirectories: true)
        let existingOutput = customDirectory.appendingPathComponent("banner_pngcut.png")
        try Data("existing output".utf8).write(to: existingOutput)

        let prepared = try OutputPolicy.customDirectory.prepare(source: source, customDirectory: customDirectory)

        XCTAssertEqual(prepared.finalURL, customDirectory.appendingPathComponent("banner_pngcut-2.png"))
        XCTAssertEqual(try Data(contentsOf: existingOutput), Data("existing output".utf8))
        XCTAssertEqual(try Data(contentsOf: source), Data("source".utf8))
    }

    func testCustomOutputReservesDistinctDestinationsForSameNameSourcesInOneBatch() throws {
        let customDirectory = directory.appendingPathComponent("output", isDirectory: true)
        let firstSourceDirectory = directory.appendingPathComponent("a", isDirectory: true)
        let secondSourceDirectory = directory.appendingPathComponent("b", isDirectory: true)
        try FileManager.default.createDirectory(at: customDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: firstSourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondSourceDirectory, withIntermediateDirectories: true)
        let firstSource = firstSourceDirectory.appendingPathComponent("icon.png")
        let secondSource = secondSourceDirectory.appendingPathComponent("icon.png")
        try Data("first source".utf8).write(to: firstSource)
        try Data("second source".utf8).write(to: secondSource)

        let first = try OutputPolicy.customDirectory.prepare(source: firstSource, customDirectory: customDirectory)
        let second = try OutputPolicy.customDirectory.prepare(
            source: secondSource,
            customDirectory: customDirectory,
            reservedFinalURLs: [first.finalURL]
        )

        XCTAssertEqual(first.finalURL, customDirectory.appendingPathComponent("icon_pngcut.png"))
        XCTAssertEqual(second.finalURL, customDirectory.appendingPathComponent("icon_pngcut-2.png"))
        XCTAssertEqual(try Data(contentsOf: firstSource), Data("first source".utf8))
        XCTAssertEqual(try Data(contentsOf: secondSource), Data("second source".utf8))
    }

    func testCustomOutputReservesDistinctDestinationsForSourceNamesThatDifferOnlyByCase() throws {
        let customDirectory = directory.appendingPathComponent("output", isDirectory: true)
        let firstSourceDirectory = directory.appendingPathComponent("a", isDirectory: true)
        let secondSourceDirectory = directory.appendingPathComponent("b", isDirectory: true)
        try FileManager.default.createDirectory(at: customDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: firstSourceDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondSourceDirectory, withIntermediateDirectories: true)
        let firstSource = firstSourceDirectory.appendingPathComponent("icon.png")
        let secondSource = secondSourceDirectory.appendingPathComponent("ICON.png")
        try Data("first source".utf8).write(to: firstSource)
        try Data("second source".utf8).write(to: secondSource)

        let first = try OutputPolicy.customDirectory.prepare(source: firstSource, customDirectory: customDirectory)
        let second = try OutputPolicy.customDirectory.prepare(
            source: secondSource,
            customDirectory: customDirectory,
            reservedFinalURLs: [first.finalURL]
        )

        XCTAssertEqual(second.finalURL, customDirectory.appendingPathComponent("ICON_pngcut-2.png"))
        XCTAssertEqual(try Data(contentsOf: firstSource), Data("first source".utf8))
        XCTAssertEqual(try Data(contentsOf: secondSource), Data("second source".utf8))
    }

    func testOverwriteKeepsSourceAsFinalAndUsesDifferentTemporarySibling() throws {
        let prepared = try OutputPolicy.overwrite.prepare(source: source)

        XCTAssertEqual(prepared.finalURL, source)
        XCTAssertNotEqual(prepared.temporaryURL, source)
        XCTAssertEqual(prepared.temporaryURL.deletingLastPathComponent(), directory)
    }

    func testGeneratedGIFWithOverwriteUsesAdjacentNonReplacingOutput() throws {
        var planner = OutputPlanner(policy: .overwrite, customDirectory: nil, reservedFinalURLs: [])

        let prepared = try planner.prepareGeneratedGIF(
            representativeSource: source,
            outputFileName: "walk.gif"
        )

        XCTAssertEqual(prepared.finalURL, directory.appendingPathComponent("walk.gif"))
        XCTAssertFalse(prepared.allowsReplacingExistingFile)
        XCTAssertEqual(prepared.temporaryURL.deletingLastPathComponent(), directory)
    }

    func testGeneratedGIFAvoidsExistingOutputName() throws {
        let existingOutput = directory.appendingPathComponent("walk.gif")
        try Data("existing output".utf8).write(to: existingOutput)
        var planner = OutputPlanner(policy: .adjacent, customDirectory: nil, reservedFinalURLs: [])

        let prepared = try planner.prepareGeneratedGIF(
            representativeSource: source,
            outputFileName: "walk.gif"
        )

        XCTAssertEqual(prepared.finalURL, directory.appendingPathComponent("walk-2.gif"))
        XCTAssertEqual(try Data(contentsOf: existingOutput), Data("existing output".utf8))
    }

    func testGeneratedGIFReservesDistinctNamesInOneBatch() throws {
        var planner = OutputPlanner(policy: .adjacent, customDirectory: nil, reservedFinalURLs: [])

        let first = try planner.prepareGeneratedGIF(
            representativeSource: source,
            outputFileName: "walk.gif"
        )
        let second = try planner.prepareGeneratedGIF(
            representativeSource: source,
            outputFileName: "walk.gif"
        )

        XCTAssertEqual(first.finalURL, directory.appendingPathComponent("walk.gif"))
        XCTAssertEqual(second.finalURL, directory.appendingPathComponent("walk-2.gif"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: first.finalURL.path))
    }

    func testGeneratedGIFFolderImportPreservesRepresentativeRelativeDirectory() throws {
        let selectedRoot = directory.appendingPathComponent("root", isDirectory: true)
        let nestedDirectory = selectedRoot.appendingPathComponent("nested", isDirectory: true)
        try FileManager.default.createDirectory(at: nestedDirectory, withIntermediateDirectories: true)
        let representativeSource = nestedDirectory.appendingPathComponent("frame-001.png")
        try Data("frame".utf8).write(to: representativeSource)
        var planner = OutputPlanner(policy: .adjacent, customDirectory: nil, reservedFinalURLs: [])

        let prepared = try planner.prepareGeneratedGIF(
            representativeSource: representativeSource,
            outputFileName: "walk.gif",
            importedFolderRoot: selectedRoot
        )

        XCTAssertEqual(
            prepared.finalURL,
            directory.appendingPathComponent("root_pngcut/nested/walk.gif")
        )
        XCTAssertFalse(prepared.allowsReplacingExistingFile)
    }

    func testEachPreparedOutputGetsUniqueTemporarySibling() throws {
        let first = try OutputPolicy.adjacent.prepare(source: source)
        let second = try OutputPolicy.adjacent.prepare(source: source)

        XCTAssertNotEqual(first.temporaryURL, second.temporaryURL)
        XCTAssertEqual(first.temporaryURL.deletingLastPathComponent(), directory)
        XCTAssertEqual(second.temporaryURL.deletingLastPathComponent(), directory)
    }

    func testCommitMovesCompletedTemporaryOutputToFinalDestination() throws {
        let prepared = try OutputPolicy.adjacent.prepare(source: source)
        try Data("compressed".utf8).write(to: prepared.temporaryURL)

        try prepared.commit()

        XCTAssertEqual(try Data(contentsOf: prepared.finalURL), Data("compressed".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: prepared.temporaryURL.path))
    }

    func testTemporaryOutputDoesNotReplaceOriginalUntilCommit() throws {
        let prepared = try OutputPolicy.overwrite.prepare(source: source)
        try Data("compressed".utf8).write(to: prepared.temporaryURL)

        XCTAssertEqual(try Data(contentsOf: source), Data("source".utf8))

        try prepared.commit()

        XCTAssertEqual(try Data(contentsOf: source), Data("compressed".utf8))
    }
}
