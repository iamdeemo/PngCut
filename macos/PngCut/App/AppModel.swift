import AppKit
import Combine
import Foundation
import OSLog

private let importLogger = Logger(subsystem: "com.pngcut.app", category: "import")

enum CompressionMode: String, CaseIterable, Equatable {
    case lossless
    case balanced

    var title: String {
        switch self {
        case .lossless: "无损"
        case .balanced: "平衡"
        }
    }
}

struct AppSettings: Equatable {
    var mode: CompressionMode = .lossless
    var outputPolicy: OutputPolicy = .adjacent
    var customOutputDirectory: URL?
    var outputNamingSuffix: OutputNamingSuffix = .defaultValue
    var gif: GIFSettings = GIFSettings()
}

struct ImportResolution: Identifiable, Equatable, Sendable {
    let id: UUID
    let regularImages: [DiscoveredImage]
    let sequences: [PNGSequence]
    let totalCandidateFrameCount: Int

    init(
        id: UUID = UUID(),
        regularImages: [DiscoveredImage],
        sequences: [PNGSequence],
        totalCandidateFrameCount: Int? = nil
    ) {
        self.id = id
        self.regularImages = regularImages
        self.sequences = sequences
        self.totalCandidateFrameCount = totalCandidateFrameCount
            ?? sequences.reduce(0) { $0 + $1.frameURLs.count }
    }

    var convertMessage: String {
        "发现达到阈值的连续编号 PNG（共 \(totalCandidateFrameCount) 张），是否转 GIF？"
    }
}

enum ImportDecision: Identifiable, Equatable, Sendable {
    case sequenceDetected(ImportResolution)
    case noSequenceDetected(ImportResolution)
    case noSequenceNotice

    var id: String {
        switch self {
        case let .sequenceDetected(resolution):
            "sequence-\(resolution.id.uuidString)"
        case let .noSequenceDetected(resolution):
            "no-sequence-\(resolution.id.uuidString)"
        case .noSequenceNotice:
            "no-sequence-notice"
        }
    }
}

private struct ImportDiscoveryResult: Sendable {
    let resolution: ImportResolution
    let skippedNonImageCount: Int
}

private struct SequencePreflightResult: Sendable {
    let sequence: PNGSequence
    let dimensionsAreValid: Bool
}

private func makeDefaultCompressor(
    for engine: CompressionEngine,
    mode: CompressionMode
) -> any ImageCompressor {
    switch engine {
    case .oxipng:
        OxipngCompressor()
    case .pngquant:
        PngquantCompressor()
    case .mozjpeg:
        MozJPEGCompressor()
    case .gifsicle:
        GifsicleCompressor(mode: mode)
    case .gifski:
        UnconfiguredCompressor(engine: engine)
    }
}

private struct UnconfiguredCompressor: ImageCompressor {
    let engine: CompressionEngine

    func compress(
        source: URL,
        temporaryDestination: URL,
        progress: @escaping @Sendable (Double) -> Void
    ) async throws -> CompressionOutcome {
        throw CompressionFailure(
            code: .engineUnavailable,
            technicalMessage: "No compressor is configured for \(engine.rawValue)."
        )
    }
}

@MainActor
final class AppModel: ObservableObject {
    typealias CompressorFactory = (CompressionEngine, CompressionMode) -> any ImageCompressor

    @Published var settings: AppSettings {
        didSet { persist(settings) }
    }
    @Published private(set) var tasks: [CompressionTask]
    @Published private(set) var skippedNonPNGCount = 0
    @Published private(set) var activeImportDecision: ImportDecision?

    private let fileDiscovery: FileDiscovery
    private let sequenceDetector: any PNGSequenceDetecting
    private let sequenceEncoderFactory: () -> any GifskiSequenceEncoding
    private let preferences: UserDefaults
    private let compressorFactory: CompressorFactory
    private var queue: CompressionQueue?
    private var enqueueTail: Task<Void, Never>?
    private var importDiscoveryTail: Task<Void, Never>?
    private var pendingImportResolutions: [ImportResolution] = []
    @Published private var isPreparingSequenceImport = false
    @Published private var pendingDiscoveryCount = 0
    @Published private var pendingQueueMutationCount = 0
    private var queueGeneration = UUID()
    private var reservedOutputURLs: Set<URL>

    init(
        settings: AppSettings = AppSettings(),
        tasks: [CompressionTask] = [],
        fileDiscovery: FileDiscovery = FileDiscovery(),
        preferences: UserDefaults = .standard,
        loadPersistedSettings: Bool = true,
        sequenceDetector: any PNGSequenceDetecting = PNGSequenceDetector(),
        sequenceEncoderFactory: @escaping () -> any GifskiSequenceEncoding = { GifskiSequenceEncoder() },
        compressorFactory: @escaping CompressorFactory = { engine, mode in
            makeDefaultCompressor(for: engine, mode: mode)
        }
    ) {
        self.preferences = preferences
        self.settings = loadPersistedSettings ? Self.loadSettings(from: preferences) : settings
        self.tasks = tasks
        self.fileDiscovery = fileDiscovery
        self.sequenceDetector = sequenceDetector
        self.sequenceEncoderFactory = sequenceEncoderFactory
        self.compressorFactory = compressorFactory
        self.reservedOutputURLs = Set(tasks.compactMap(\.outputURL))
    }

    convenience init(
        settings: AppSettings = AppSettings(),
        tasks: [CompressionTask] = [],
        fileDiscovery: FileDiscovery = FileDiscovery(),
        preferences: UserDefaults = .standard,
        loadPersistedSettings: Bool = true,
        sequenceDetector: any PNGSequenceDetecting = PNGSequenceDetector(),
        sequenceEncoderFactory: @escaping () -> any GifskiSequenceEncoding = { GifskiSequenceEncoder() },
        compressorFactory: @escaping (CompressionEngine) -> any ImageCompressor
    ) {
        self.init(
            settings: settings,
            tasks: tasks,
            fileDiscovery: fileDiscovery,
            preferences: preferences,
            loadPersistedSettings: loadPersistedSettings,
            sequenceDetector: sequenceDetector,
            sequenceEncoderFactory: sequenceEncoderFactory,
            compressorFactory: { engine, _ in compressorFactory(engine) }
        )
    }

    static func preview() -> AppModel {
        AppModel(loadPersistedSettings: false)
    }

    #if DEBUG
    static func uiTestModel(arguments: [String], preferences: UserDefaults = .standard) -> AppModel? {
        if arguments.contains("--ui-test-task-states") || arguments.contains("--ui-test-finished-tasks") {
            let root = URL(fileURLWithPath: "/tmp/pngcut-ui-test", isDirectory: true)
            let processing = CompressionTask(
                sourceURL: root.appendingPathComponent("processing.png"),
                displayName: "processing.png",
                originalFileSize: 2_400_000,
                state: .processing,
                progress: 0.63,
                format: .png,
                engine: .oxipng,
                displayMode: .lossless
            )
            let completed = CompressionTask(
                sourceURL: root.appendingPathComponent("complete.jpg"),
                displayName: "complete.jpg",
                outputURL: root.appendingPathComponent("complete_pngcut.jpg"),
                originalFileSize: 3_000_000,
                compressedFileSize: 1_800_000,
                state: .completed,
                progress: 1,
                format: .jpeg,
                engine: .mozjpeg,
                displayMode: .balanced
            )
            let failed = CompressionTask(
                sourceURL: root.appendingPathComponent("failed.gif"),
                displayName: "failed.gif",
                originalFileSize: 1_200_000,
                state: .failed(CompressionFailure(
                    code: .engineFailed,
                    technicalMessage: "UI fixture failure"
                )),
                progress: 0.42,
                format: .gif,
                engine: .gifsicle,
                displayMode: .lossless
            )
            return AppModel(
                tasks: arguments.contains("--ui-test-finished-tasks")
                    ? [completed, failed]
                    : [processing, completed, failed],
                preferences: preferences,
                loadPersistedSettings: false
            )
        }

        let model = AppModel(preferences: preferences, loadPersistedSettings: false)

        if arguments.contains("--ui-test-no-sequence-decision") {
            model.activeImportDecision = .noSequenceDetected(ImportResolution(
                regularImages: [],
                sequences: []
            ))
            return model
        }

        if arguments.contains("--ui-test-sequence-decision") {
            let root = URL(fileURLWithPath: "/tmp/pngcut-ui-test", isDirectory: true)
            let sequence = PNGSequence(
                frameURLs: (1...10).map {
                    root.appendingPathComponent("walk_\(String(format: "%04d", $0)).png")
                },
                importedFolderRoot: root,
                outputFileName: "walk.gif"
            )
            model.activeImportDecision = .sequenceDetected(ImportResolution(
                regularImages: [],
                sequences: [sequence]
            ))
            return model
        }

        return nil
    }
    #endif

    var hasCompletedOutput: Bool {
        tasks.contains { $0.state == .completed && $0.outputURL != nil }
    }

    var lastCompletedOutput: URL? {
        tasks.last { $0.state == .completed && $0.outputURL != nil }?.outputURL
    }

    var isImportDecisionPresented: Bool {
        activeImportDecision != nil
    }

    var canClearTasks: Bool {
        !tasks.isEmpty
            && pendingDiscoveryCount == 0
            && pendingQueueMutationCount == 0
            && !isPreparingSequenceImport
            && pendingImportResolutions.isEmpty
            && !isImportDecisionPresented
            && !tasks.contains { $0.state == .queued || $0.state == .processing }
    }

    @discardableResult
    func clearTasks() -> Bool {
        guard canClearTasks else { return false }

        // An idle queue can still have progress callbacks waiting on the main actor.
        queueGeneration = UUID()
        queue = nil
        enqueueTail = nil
        importDiscoveryTail = nil
        reservedOutputURLs.removeAll()
        skippedNonPNGCount = 0
        tasks = []
        return true
    }

    func add(urls: [URL]) {
        pendingDiscoveryCount += 1
        importLogger.notice("Import accepted: inputCount=\(urls.count, privacy: .public)")
        let previousDiscovery = importDiscoveryTail
        let fileDiscovery = fileDiscovery
        let sequenceDetector = sequenceDetector
        let importTask = Task { [weak self] in
            await previousDiscovery?.value
            let result = await Task.detached(priority: .utility) {
                let discovery = fileDiscovery.discover(urls: urls)
                let sequences = sequenceDetector.detect(in: discovery.images)
                let candidateURLs = Set(sequences.flatMap(\.frameURLs))
                let regularImages = discovery.images.filter { !candidateURLs.contains($0.fileURL) }
                return ImportDiscoveryResult(
                    resolution: ImportResolution(
                        regularImages: regularImages,
                        sequences: sequences
                    ),
                    skippedNonImageCount: discovery.skippedNonImageCount
                )
            }.value
            importLogger.notice(
                "Import discovery completed: images=\(result.resolution.regularImages.count, privacy: .public), sequences=\(result.resolution.sequences.count, privacy: .public), skipped=\(result.skippedNonImageCount, privacy: .public)"
            )
            self?.receiveImportDiscovery(result)
            self?.pendingDiscoveryCount -= 1
        }
        importDiscoveryTail = importTask
    }

    func resolveSequenceDecision(convertSequence: Bool) {
        guard case let .sequenceDetected(resolution)? = activeImportDecision else {
            return
        }

        activeImportDecision = nil
        if convertSequence {
            updateGIFSettings { $0.isPNGSequenceConversionEnabled = true }
            prepareAndEnqueueConvertedSequences(resolution)
        } else {
            enqueueRegularImages(in: resolution, includingSequenceFrames: true)
        }
        processNextImportResolutionIfPossible()
    }

    func resolveNoSequenceDecision(compressInstead: Bool) {
        guard case let .noSequenceDetected(resolution)? = activeImportDecision else {
            return
        }

        if compressInstead {
            activeImportDecision = nil
            updateGIFSettings { $0.isPNGSequenceConversionEnabled = false }
            enqueueRegularImages(in: resolution, includingSequenceFrames: false)
            processNextImportResolutionIfPossible()
        } else {
            activeImportDecision = .noSequenceNotice
        }
    }

    func dismissNoSequenceNotice() {
        guard case .noSequenceNotice? = activeImportDecision else {
            return
        }

        activeImportDecision = nil
        processNextImportResolutionIfPossible()
    }

    func retryFailed() {
        guard let queue,
              tasks.contains(where: { $0.state.isFailed && $0.isRetryable }) else { return }
        pendingQueueMutationCount += 1
        Task { [weak self] in
            await queue.retryFailed()
            self?.pendingQueueMutationCount -= 1
        }
    }

    func revealOutput() {
        if settings.outputPolicy == .customDirectory,
           let directory = settings.customOutputDirectory {
            NSWorkspace.shared.open(directory)
            return
        }
        guard let output = lastCompletedOutput else { return }
        NSWorkspace.shared.activateFileViewerSelecting([output])
    }

    func setCompressionMode(_ mode: CompressionMode) {
        settings.mode = mode
    }

    private func receiveImportDiscovery(_ result: ImportDiscoveryResult) {
        skippedNonPNGCount += result.skippedNonImageCount
        guard !result.resolution.regularImages.isEmpty || !result.resolution.sequences.isEmpty else {
            importLogger.notice("Import finished without supported images")
            return
        }
        pendingImportResolutions.append(result.resolution)
        processNextImportResolutionIfPossible()
    }

    private func processNextImportResolutionIfPossible() {
        guard activeImportDecision == nil,
              !isPreparingSequenceImport else {
            return
        }

        while !pendingImportResolutions.isEmpty {
            let resolution = pendingImportResolutions.removeFirst()
            if !resolution.sequences.isEmpty {
                if settings.gif.isPNGSequenceConversionEnabled {
                    importLogger.notice("Import decision: convert numbered PNG sequence")
                    prepareAndEnqueueConvertedSequences(resolution)
                    return
                }
                importLogger.notice("Import decision: show PNG sequence confirmation")
                activeImportDecision = .sequenceDetected(resolution)
                return
            }

            if settings.gif.isPNGSequenceConversionEnabled {
                importLogger.notice("Import decision: show ordinary-compression confirmation")
                activeImportDecision = .noSequenceDetected(resolution)
                return
            }
            importLogger.notice("Import decision: enqueue ordinary compression")
            enqueueRegularImages(in: resolution, includingSequenceFrames: false)
        }
    }

    private func prepareAndEnqueueConvertedSequences(_ resolution: ImportResolution) {
        isPreparingSequenceImport = true
        let sequenceDetector = sequenceDetector
        Task { [weak self] in
            let preflightResults = await Task.detached(priority: .utility) {
                resolution.sequences.map { sequence in
                    SequencePreflightResult(
                        sequence: sequence,
                        dimensionsAreValid: (try? sequenceDetector.validateFrameDimensions(sequence)) != nil
                    )
                }
            }.value
            guard let self else { return }
            self.enqueueConvertedResolution(resolution, preflightResults: preflightResults)
            self.isPreparingSequenceImport = false
            self.processNextImportResolutionIfPossible()
        }
    }

    private func enqueueConvertedResolution(
        _ resolution: ImportResolution,
        preflightResults: [SequencePreflightResult]
    ) {
        var prepared: [CompressionQueue.WorkItem] = []
        var failed: [CompressionQueue.WorkItem] = []
        var outputPlanner = makeOutputPlanner()

        for result in preflightResults {
            appendSequenceWorkItem(
                for: result.sequence,
                dimensionsAreValid: result.dimensionsAreValid,
                prepared: &prepared,
                failed: &failed,
                outputPlanner: &outputPlanner
            )
        }
        appendFileWorkItems(
            for: resolution.regularImages,
            prepared: &prepared,
            failed: &failed,
            outputPlanner: &outputPlanner
        )
        finishEnqueue(prepared: prepared, failed: failed, outputPlanner: outputPlanner)
    }

    private func enqueueRegularImages(in resolution: ImportResolution, includingSequenceFrames: Bool) {
        var images = resolution.regularImages
        if includingSequenceFrames {
            images.append(contentsOf: resolution.sequences.flatMap { sequence in
                sequence.frameURLs.map {
                    DiscoveredImage(
                        fileURL: $0,
                        importedFolderRoot: sequence.importedFolderRoot,
                        format: .png
                    )
                }
            })
        }

        var prepared: [CompressionQueue.WorkItem] = []
        var failed: [CompressionQueue.WorkItem] = []
        var outputPlanner = makeOutputPlanner()
        appendFileWorkItems(
            for: images,
            prepared: &prepared,
            failed: &failed,
            outputPlanner: &outputPlanner
        )
        finishEnqueue(prepared: prepared, failed: failed, outputPlanner: outputPlanner)
    }

    private func makeOutputPlanner() -> OutputPlanner {
        OutputPlanner(
            policy: settings.outputPolicy,
            customDirectory: settings.customOutputDirectory,
            reservedFinalURLs: reservedOutputURLs,
            namingSuffix: settings.outputNamingSuffix
        )
    }

    private func appendSequenceWorkItem(
        for sequence: PNGSequence,
        dimensionsAreValid: Bool,
        prepared: inout [CompressionQueue.WorkItem],
        failed: inout [CompressionQueue.WorkItem],
        outputPlanner: inout OutputPlanner
    ) {
        guard let representativeSource = sequence.frameURLs.first else {
            return
        }

        guard dimensionsAreValid else {
            failed.append(CompressionQueue.WorkItem(
                task: failedSequenceTask(
                    sequence: sequence,
                    sourceURL: representativeSource,
                    failure: CompressionFailure(
                        code: .outputInvalid,
                        technicalMessage: "帧尺寸不一致，无法转 GIF"
                    )
                ),
                operation: .pngSequence(
                    sequenceEncoderFactory(),
                    quality: gifskiQuality(for: settings.mode),
                    frameRate: settings.gif.frameRate.value,
                    loop: settings.gif.loop
                )
            ))
            return
        }

        do {
            let output = try outputPlanner.prepareGeneratedGIF(
                representativeSource: representativeSource,
                outputFileName: sequence.outputFileName,
                importedFolderRoot: sequence.importedFolderRoot
            )
            let task = CompressionTask(
                sourceURL: representativeSource,
                sourceURLs: sequence.frameURLs,
                displayName: output.finalURL.lastPathComponent,
                inputKind: .pngSequence(frameCount: sequence.frameURLs.count),
                outputURL: output.finalURL,
                temporaryOutputURL: output.temporaryURL,
                allowsReplacingExistingOutput: output.allowsReplacingExistingFile,
                originalFileSize: totalFileSize(at: sequence.frameURLs),
                format: .gif,
                engine: .gifski,
                displayMode: settings.mode
            )
            prepared.append(CompressionQueue.WorkItem(
                task: task,
                operation: .pngSequence(
                    sequenceEncoderFactory(),
                    quality: gifskiQuality(for: settings.mode),
                    frameRate: settings.gif.frameRate.value,
                    loop: settings.gif.loop
                )
            ))
        } catch let error as OutputPolicyError {
            failed.append(CompressionQueue.WorkItem(
                task: failedSequenceTask(
                    sequence: sequence,
                    sourceURL: representativeSource,
                    failure: CompressionFailure(
                        code: .outputPolicyInvalid,
                        technicalMessage: error.localizedDescription
                    )
                ),
                operation: .pngSequence(
                    sequenceEncoderFactory(),
                    quality: gifskiQuality(for: settings.mode),
                    frameRate: settings.gif.frameRate.value,
                    loop: settings.gif.loop
                )
            ))
        } catch {
            failed.append(CompressionQueue.WorkItem(
                task: failedSequenceTask(
                    sequence: sequence,
                    sourceURL: representativeSource,
                    failure: CompressionFailure(
                        code: .outputPolicyInvalid,
                        technicalMessage: error.localizedDescription
                    )
                ),
                operation: .pngSequence(
                    sequenceEncoderFactory(),
                    quality: gifskiQuality(for: settings.mode),
                    frameRate: settings.gif.frameRate.value,
                    loop: settings.gif.loop
                )
            ))
        }
    }

    private func failedSequenceTask(
        sequence: PNGSequence,
        sourceURL: URL,
        failure: CompressionFailure
    ) -> CompressionTask {
        CompressionTask(
            sourceURL: sourceURL,
            sourceURLs: sequence.frameURLs,
            displayName: sequence.outputFileName,
            inputKind: .pngSequence(frameCount: sequence.frameURLs.count),
            isRetryable: false,
            originalFileSize: totalFileSize(at: sequence.frameURLs),
            state: .failed(failure),
            format: .gif,
            engine: .gifski,
            displayMode: settings.mode
        )
    }

    private func appendFileWorkItems(
        for images: [DiscoveredImage],
        prepared: inout [CompressionQueue.WorkItem],
        failed: inout [CompressionQueue.WorkItem],
        outputPlanner: inout OutputPlanner
    ) {
        for image in images {
            let sourceURL = image.fileURL
            guard let configuration = compressionConfiguration(for: image.format) else {
                continue
            }
            let compressor = compressorFactory(configuration.engine, configuration.displayMode)
            do {
                let output = try outputPlanner.prepare(
                    source: sourceURL,
                    importedFolderRoot: image.importedFolderRoot
                )
                prepared.append(
                    CompressionQueue.WorkItem(task: CompressionTask(
                        sourceURL: sourceURL,
                        outputURL: output.finalURL,
                        temporaryOutputURL: output.temporaryURL,
                        allowsReplacingExistingOutput: output.allowsReplacingExistingFile,
                        originalFileSize: fileSize(at: sourceURL),
                        format: image.format,
                        engine: configuration.engine,
                        displayMode: configuration.displayMode
                    ), compressor: compressor)
                )
            } catch let error as OutputPolicyError {
                failed.append(
                    CompressionQueue.WorkItem(task: CompressionTask(
                        sourceURL: sourceURL,
                        state: .failed(CompressionFailure(
                            code: .outputPolicyInvalid,
                            technicalMessage: error.localizedDescription
                        )),
                        format: image.format,
                        engine: configuration.engine,
                        displayMode: configuration.displayMode
                    ), compressor: compressor)
                )
            } catch {
                failed.append(
                    CompressionQueue.WorkItem(task: CompressionTask(
                        sourceURL: sourceURL,
                        state: .failed(CompressionFailure(
                            code: .outputPolicyInvalid,
                            technicalMessage: error.localizedDescription
                        )),
                        format: image.format,
                        engine: configuration.engine,
                        displayMode: configuration.displayMode
                    ), compressor: compressor)
                )
            }
        }
    }

    private func finishEnqueue(
        prepared: [CompressionQueue.WorkItem],
        failed: [CompressionQueue.WorkItem],
        outputPlanner: OutputPlanner
    ) {
        reservedOutputURLs = outputPlanner.plannedFinalURLs
        startQueue(with: prepared, failed: failed)
    }

    private func startQueue(with preparedTasks: [CompressionQueue.WorkItem], failed failedTasks: [CompressionQueue.WorkItem]) {
        guard !preparedTasks.isEmpty || !failedTasks.isEmpty else {
            importLogger.error("Import enqueue produced no work items")
            return
        }
        importLogger.notice("Import queue started: prepared=\(preparedTasks.count, privacy: .public), failed=\(failedTasks.count, privacy: .public)")
        let queue = existingOrNewQueue(defaultCompressor: UnconfiguredCompressor(engine: .oxipng))

        let previousEnqueue = enqueueTail
        pendingQueueMutationCount += 1
        let enqueue = Task { [weak self] in
            await previousEnqueue?.value
            await queue.recordFailed(failedTasks)
            await queue.enqueue(preparedTasks)
            self?.pendingQueueMutationCount -= 1
        }
        enqueueTail = enqueue
    }

    private func existingOrNewQueue(defaultCompressor: any ImageCompressor) -> CompressionQueue {
        if let queue {
            return queue
        }
        let generation = queueGeneration
        let queue = CompressionQueue(compressor: defaultCompressor) { [weak self] tasks in
            guard let self, self.queueGeneration == generation else { return }
            self.tasks = tasks
        }
        self.queue = queue
        return queue
    }

    private func compressionConfiguration(for format: ImageFormat) -> (engine: CompressionEngine, displayMode: CompressionMode)? {
        switch format {
        case .png:
            switch settings.mode {
            case .lossless: return (.oxipng, .lossless)
            case .balanced: return (.pngquant, .balanced)
            }
        case .jpeg:
            return (.mozjpeg, .balanced)
        case .gif:
            return (.gifsicle, settings.mode)
        }
    }

    private func gifskiQuality(for mode: CompressionMode) -> Int {
        switch mode {
        case .lossless: 100
        case .balanced: 80
        }
    }

    private func totalFileSize(at urls: [URL]) -> Int64? {
        var total: Int64 = 0
        for url in urls {
            guard let size = fileSize(at: url) else {
                return nil
            }
            total += size
        }
        return total
    }

    private func fileSize(at url: URL) -> Int64? {
        guard let value = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
            return nil
        }
        return Int64(value)
    }

    private func updateGIFSettings(_ update: (inout GIFSettings) -> Void) {
        var updatedSettings = settings
        update(&updatedSettings.gif)
        settings = updatedSettings
    }

    private func persist(_ settings: AppSettings) {
        preferences.set(settings.outputPolicy.persistenceValue, forKey: PreferenceKey.outputPolicy)
        preferences.set(settings.mode.rawValue, forKey: PreferenceKey.compressionMode)
        preferences.set(settings.customOutputDirectory?.path, forKey: PreferenceKey.customOutputDirectory)
        preferences.set(settings.outputNamingSuffix.value, forKey: PreferenceKey.outputNamingSuffix)
        preferences.set(settings.gif.isPNGSequenceConversionEnabled, forKey: PreferenceKey.gifSequenceEnabled)
        preferences.set(settings.gif.frameRate.value, forKey: PreferenceKey.gifFrameRate)
        preferences.set(settings.gif.frameRate.persistenceKind, forKey: PreferenceKey.gifFrameRateKind)
        preferences.set(settings.gif.loop.rawValue, forKey: PreferenceKey.gifLoop)
    }

    private static func loadSettings(from preferences: UserDefaults) -> AppSettings {
        let storedDirectory = preferences.string(forKey: PreferenceKey.customOutputDirectory).flatMap { path in
            let url = URL(fileURLWithPath: path).standardizedFileURL
            var isDirectory: ObjCBool = false
            return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue ? url : nil
        }
        let policy = OutputPolicy(persistenceValue: preferences.string(forKey: PreferenceKey.outputPolicy))
        let mode = CompressionMode(rawValue: preferences.string(forKey: PreferenceKey.compressionMode) ?? "") ?? .lossless
        let storedSuffix = (preferences.object(forKey: PreferenceKey.outputNamingSuffix) as? String)
            .flatMap { try? OutputNamingSuffix($0) }
        return AppSettings(
            mode: mode,
            outputPolicy: policy == .customDirectory && storedDirectory == nil ? .adjacent : policy,
            customOutputDirectory: storedDirectory,
            outputNamingSuffix: storedSuffix ?? .defaultValue,
            gif: gifSettings(from: preferences)
        )
    }

    private static func gifSettings(from preferences: UserDefaults) -> GIFSettings {
        let defaults = GIFSettings()
        let isEnabled = preferences.object(forKey: PreferenceKey.gifSequenceEnabled) as? Bool
            ?? defaults.isPNGSequenceConversionEnabled
        let storedFrameRate = preferences.object(forKey: PreferenceKey.gifFrameRate) as? Int
        let frameRate: GIFFrameRate
        switch preferences.string(forKey: PreferenceKey.gifFrameRateKind) {
        case "preset" where GIFFrameRate.presetValues.contains(storedFrameRate ?? -1):
            frameRate = .preset(storedFrameRate!)
        case "custom" where storedFrameRate.flatMap(GIFFrameRate.custom(validating:)) != nil:
            frameRate = GIFFrameRate.custom(validating: storedFrameRate!)!
        default:
            frameRate = defaults.frameRate
        }
        let loop = preferences.string(forKey: PreferenceKey.gifLoop)
            .flatMap(GIFLoop.init(rawValue:))
            ?? defaults.loop
        return GIFSettings(
            isPNGSequenceConversionEnabled: isEnabled,
            frameRate: frameRate,
            loop: loop
        )
    }
}

private enum PreferenceKey {
    static let outputPolicy = "pngcut.output-policy"
    static let compressionMode = "pngcut.compression-mode"
    static let customOutputDirectory = "pngcut.custom-output-directory"
    static let outputNamingSuffix = "pngcut.output-naming-suffix"
    static let gifSequenceEnabled = "pngcut.gif.sequence-enabled"
    static let gifFrameRate = "pngcut.gif.frame-rate"
    static let gifFrameRateKind = "pngcut.gif.frame-rate-kind"
    static let gifLoop = "pngcut.gif.loop"
}

private extension GIFFrameRate {
    var persistenceKind: String {
        switch self {
        case .preset: "preset"
        case .custom: "custom"
        }
    }
}

private extension OutputPolicy {
    var persistenceValue: String {
        switch self {
        case .adjacent: "adjacent"
        case .customDirectory: "customDirectory"
        case .overwrite: "overwrite"
        }
    }

    init(persistenceValue: String?) {
        switch persistenceValue {
        case "customDirectory": self = .customDirectory
        case "overwrite": self = .overwrite
        default: self = .adjacent
        }
    }
}
