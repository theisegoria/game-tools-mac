import Foundation
import GTCore
import NeuralTextureKit
import Observation

/// Training and comparing for one asset: a material to train on, or a finished texture.
/// Keep one session per open asset and call `update` when the project or a job changes.
@MainActor @Observable public final class TextureSession {
    public enum Stage: Equatable {
        /// Nothing was trained yet, or the person went back to the settings.
        case none
        case waiting(JobStatus), running(JobStatus), failed(JobStatus), canceled(JobStatus), done
    }

    public private(set) var context: EditorContext
    private(set) var isAsking = false
    private(set) var problem: CommandError?

    struct Settings: Equatable {
        var preset = QualityPreset.quality
        var length = TrainingLength.standard
        /// nil trains at the material's own size.
        var maxSize: Int?
        var name = ""
    }
    var settings = Settings()

    struct Scan: Equatable { let trainable: Bool; let size: Int; let roles: [ChannelRole]; let problems: [String] }
    private(set) var scan: Scan?
    private(set) var scanProblem: CommandError?

    struct Loss: Identifiable, Equatable { let step: Int; let value: Double; var id: Int { step } }
    private(set) var losses: [Loss] = []
    /// The person went back to the settings. Runs up to this number no longer matter.
    private var leftBehind: Int?

    enum View: String, CaseIterable, Identifiable { case split, difference; var id: Self { self } }
    var view = View.split
    var split = 0.5
    var role = ChannelRole.albedo { didSet { if role != oldValue { draw() } } }
    private(set) var comparison: TextureComparison?
    private(set) var pictures: TextureComparison.Pictures?
    private(set) var comparisonProblem: String?

    struct Quality: Equatable { let mean: Double; let channels: [ChannelRole: Double]; let sameMaterial: Bool? }
    private(set) var quality: Quality?

    typealias Loader = @Sendable (URL, URL?) async throws -> TextureComparison
    @ObservationIgnored private let load: Loader
    @ObservationIgnored private var lossJob: Int?
    @ObservationIgnored private var comparing: Task<Void, Never>?
    @ObservationIgnored private var drawing: Task<Void, Never>?
    @ObservationIgnored private var scanning: Task<Void, Never>?

    public convenience init(_ context: EditorContext) {
        self.init(context) { texture, material in
            let work = Task.detached(priority: .userInitiated) { try TextureComparison.load(texture: texture, material: material) }
            return try await withTaskCancellationHandler { try await work.value } onCancel: { work.cancel() }
        }
    }
    init(_ context: EditorContext, load: @escaping Loader) {
        self.context = context; self.load = load
        settings.name = isTexture ? String(localized: "\(context.asset.name) 2") : context.asset.name
        collectLoss(); readScan(); compare()
    }

    /// For previews: everything is already there.
    init(_ context: EditorContext, scan: Scan?, comparison: TextureComparison? = nil, quality: Quality? = nil, losses: [Loss] = []) {
        self.context = context; self.scan = scan; self.comparison = comparison; self.quality = quality; self.losses = losses
        load = { _, _ in throw CancellationError() }
        settings.name = context.asset.name
        lossJob = job?.id
        pictures = comparison?.pictures(role)
    }

    // MARK: What there is

    var isTexture: Bool { context.asset.kind == NTEXFormat.fileExtension }
    /// The id of the material to train on.
    var material: String? { isTexture ? context.asset.origin?.sources.first { $0.role == "material" }?.asset : context.asset.id }
    private var materialURL: URL? { isTexture ? context.sources["material"] : context.url }
    private var textureURL: URL? { isTexture ? context.url : context.sources["texture"] }

    /// The newest training of this material that is still of interest.
    var job: JobStatus? {
        guard let material else { return nil }
        return context.jobs.filter { j in
            j.request.command == "texture.train" && j.id > leftBehind ?? 0 && j.request.sources.contains { $0.asset == material }
        }.max { $0.id < $1.id }
    }

    public var stage: Stage {
        if let job {
            switch job.state {
            case .waitingForApproval, .queued, .paused: return .waiting(job)
            case .running, .stopping: return .running(job)
            // A finished texture is not affected by another run's bad end; the jobs list shows that.
            case .failed: if !isTexture { return .failed(job) }
            case .canceled: if !isTexture { return .canceled(job) }
            case .done: return .done
            }
        }
        return textureURL == nil || leftBehind != nil ? .none : .done
    }
    /// The texture the last run added, when it isn't the one on screen.
    var trained: String? { isTexture ? nil : job?.asset }

    /// Bytes on disk, worked out as the trainer does.
    func estimate(_ preset: QualityPreset) -> Int? {
        guard let scan, scan.trainable, !scan.roles.isEmpty else { return nil }
        let size = min(scan.size, settings.maxSize ?? scan.size)
        return SizeTarget.payloadBytes(size: size, layout: ChannelLayout(roles: scan.roles), density: preset.density, hiddenWidth: preset.hiddenWidth) + 4096
    }
    var smallerSizes: [Int] {
        guard let scan else { return [] }
        return [2048, 1024, 512, 256].filter { $0 < scan.size }
    }
    var canTrain: Bool {
        !isAsking && scan?.trainable == true && !settings.name.trimmingCharacters(in: .whitespaces).isEmpty
    }

    // MARK: From the app

    public func update(_ next: EditorContext) {
        let old = context
        context = next
        collectLoss()
        let materialChanged = isTexture ? old.sources["material"] != next.sources["material"] : old.asset.sha256 != next.asset.sha256
        if materialChanged || old.url != next.url { readScan() }
        if materialChanged || old.asset.sha256 != next.asset.sha256 || old.url != next.url || old.sources["texture"] != next.sources["texture"] { compare() }
    }

    /// Its tab is closed. Stops reading, comparing and drawing. A training is a job and goes on.
    public func close() { scanning?.cancel(); comparing?.cancel(); drawing?.cancel() }

    // MARK: Doing

    func train() async {
        guard canTrain, let material else { return }
        isAsking = true; problem = nil
        var input: [String: JSONValue] = [
            "material": .string(material), "name": .string(settings.name.trimmingCharacters(in: .whitespaces)),
            "preset": .string(settings.preset.rawValue), "length": .string(settings.length.rawValue),
        ]
        if let size = settings.maxSize { input["maxSize"] = .int(size) }
        let answer = await context.run("texture.train", .object(input))
        isAsking = false
        if !answer.ok { problem = answer.error }
    }
    func stop(_ job: JobStatus) async {
        let answer = await context.run("job.cancel", ["job": .int(job.id)])
        if !answer.ok { problem = answer.error }
    }
    /// Leaves a finished, failed or stopped run behind and shows the settings again.
    func startOver() {
        if job?.state.isFinished ?? true { leftBehind = context.jobs.map(\.id).max() ?? 0 }
    }
    func dismissProblem() { problem = nil }
    func retryScan() { readScan() }

    private func collectLoss() {
        guard let job, job.state == .running else { return }
        if lossJob != job.id { losses = []; lossJob = job.id }
        guard let step = job.metrics["step"]?.intValue, let loss = job.metrics["loss"]?.doubleValue, loss.isFinite, step > losses.last?.step ?? -1 else { return }
        losses.append(Loss(step: step, value: loss))
        // Long runs: keep every other point, so the chart stays quick.
        if losses.count > 400 { losses = losses.enumerated().filter { $0.offset % 2 == 1 }.map(\.element) }
    }

    private func readScan() {
        guard let material else { return }
        scanning?.cancel()
        scanProblem = nil
        scanning = Task {
            let answer = await context.run("texture.scan", ["material": .string(material)])
            guard !Task.isCancelled else { return }
            guard answer.ok else { scan = nil; scanProblem = answer.error; return }
            let r = answer.result
            scan = Scan(trainable: r["trainable"]?.boolValue ?? false, size: r["size"]?.intValue ?? 0,
                        roles: r["channels"]?.arrayValue?.compactMap { $0["channel"]?.stringValue.flatMap(ChannelRole.init(rawValue:)) } ?? [],
                        problems: r["problems"]?.arrayValue?.compactMap(\.stringValue) ?? [])
        }
    }

    // MARK: Comparing

    func compare() {
        comparing?.cancel()
        comparisonProblem = nil
        guard let texture = textureURL else { comparison = nil; pictures = nil; quality = nil; return }
        let material = materialURL
        comparing = Task {
            do {
                let next = try await load(texture, material)
                guard !Task.isCancelled else { return }
                comparison = next
                if !next.layout.roles.contains(role), let first = next.layout.roles.first { role = first }
                if next.original == nil { view = .split }
                draw()
            } catch {
                guard !Task.isCancelled else { return }
                comparison = nil; pictures = nil
                comparisonProblem = error.localizedDescription
                return
            }
            guard isTexture else { return }
            // The command measures the whole file, not the picture on screen.
            let answer = await context.run("texture.report", ["texture": .string(context.asset.id)])
            guard !Task.isCancelled else { return }
            quality = answer.ok ? Self.quality(answer.result) : nil
        }
    }

    static func quality(_ result: JSONValue) -> Quality? {
        guard let mean = result["meanPSNR"]?.doubleValue else { return nil }
        let rows = result["mips"]?.arrayValue?.first?["channels"]?.arrayValue ?? []
        let channels = rows.compactMap { row -> (ChannelRole, Double)? in
            guard let role = row["channel"]?.stringValue.flatMap(ChannelRole.init(rawValue:)), let psnr = row["psnr"]?.doubleValue else { return nil }
            return (role, psnr)
        }
        return Quality(mean: mean, channels: Dictionary(channels) { $1 }, sameMaterial: result["sameMaterial"]?.boolValue)
    }
    /// Falls back to what the run itself measured.
    var shownQuality: Quality? { quality ?? (isTexture ? nil : job?.metrics["result"].flatMap(Self.quality)) }

    private func draw() {
        drawing?.cancel()
        guard let comparison else { return }
        let role = role
        drawing = Task {
            let next = await Task.detached(priority: .userInitiated) { comparison.pictures(role) }.value
            if !Task.isCancelled { pictures = next }
        }
    }
}
