import Foundation
import LightRuntime
import simd
import StudioKit

// Compiled into LightModule and LightEditor, so the app shows a finished bake with the same code that checks it.
// The editor hides the tool's `Engine` behind its own, so this file always names the module.

/// A finished `light.bake`: a folder with the tool's own output, the exact project it was baked from, and its light samples.
///
///     Bake.json               what was asked for
///     Project.nlightproject   the project, without its history
///     Field.nlight            what `neural-light train` writes, with Field.nlightnames when the layers have names
///     Comparison/             what the tool's Export Comparison writes
///     Rows.f32                what `neural-light sample` writes; RowsCPU.f32 the same with --cpu
///     States/ or Door/        in place of the last four, what `state-bake` or the Door workspace writes
struct LightBake: Sendable {
    enum What: String, Codable, Sendable, CaseIterable { case field, states, door }

    struct Manifest: Codable, Sendable, Equatable {
        static let format = "gametools.lightbake"
        var format = Self.format
        var schemaVersion = 1
        var toolVersion = Studio.version
        var what = What.field
        var cpuReference = false
        var gpuTiming = false
        var fit = "standard"
        var corrections = "none"
        var degrees = 90.0
    }

    /// The parts of the tool's Visibility.json that are needed again.
    struct Report: Decodable, Sendable {
        let sampleCount, heldOutCount, boundaryCount: Int
        let gains: [Float]
        let methods: [StudioKit.Measurement]
        let wallSamples: [WallSample]
    }

    static let fileExtension = "nlightbake"
    static let manifestName = "Bake.json", projectName = "Project.nlightproject", fieldName = "Field.nlight"
    static let rowsName = "Rows.f32", cpuRowsName = "RowsCPU.f32"

    let url: URL
    let manifest: Manifest
    let project: Project

    init(_ url: URL) throws {
        self.url = url
        manifest = try JSONDecoder().decode(Manifest.self, from: Data(contentsOf: url.appending(path: Self.manifestName)))
        guard manifest.format == Manifest.format, manifest.schemaVersion == 1 else { throw StudioError("This bake was made by another version.") }
        project = try Project.read(Data(contentsOf: url.appending(path: Self.projectName)))
    }

    static func folder(_ what: What) -> String { switch what { case .field: "Comparison"; case .states: "States"; case .door: "Door" } }
    var folder: URL { url.appending(path: Self.folder(manifest.what)) }

    var files: [(name: String, bytes: Int)] {
        let names = (try? FileManager.default.subpathsOfDirectory(atPath: url.path)) ?? []
        return names.sorted().compactMap { name in
            let values = try? url.appending(path: name).resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            return values?.isRegularFile == true ? (name, values?.fileSize ?? 0) : nil
        }
    }

    func report() throws -> Report {
        try JSONDecoder().decode(Report.self, from: Data(contentsOf: url.appending(path: "Comparison/Visibility.json")))
    }

    /// The files a game loads, with the extension each one keeps.
    func gameFiles() -> [(file: URL, fileExtension: String)] {
        let stem: URL, kinds: [String]
        switch manifest.what {
        case .field: (stem, kinds) = (url.appending(path: "Field"), ["nlight", "nlightnames"])
        case .states: (stem, kinds) = (folder.appending(path: "States"), ["nlight", "nlrc", "nlightnames"])
        case .door: return []
        }
        return kinds.map { (stem.appendingPathExtension($0), $0) }.filter { FileManager.default.fileExists(atPath: $0.0.path) }
    }

    /// The same rule as the tool's own cache: gains, exposure and names don't need another bake.
    static func trainingKey(_ project: Project) -> Project {
        var key = project
        key["exposure"] = 0
        key["warm"] = 1
        key["cool"] = 1
        for i in 0..<32 { key.values.removeValue(forKey: Project.layerID(i)) }
        key.layerNames = nil
        key.name = ""
        key.inputName = nil
        return key
    }

    /// Whether it has everything that showing it needs. A bake can end without some of it, and still be right for a game.
    var isWhole: Bool {
        manifest.what == .field && ["Comparison/Visibility.json", Self.rowsName].allSatisfy { FileManager.default.fileExists(atPath: url.appending(path: $0).path) }
    }

    /// Whether this field bake is still right for `project`.
    func fits(_ project: Project) -> Bool { isWhole && Self.trainingKey(self.project) == Self.trainingKey(project) }

    static func gains(_ project: Project) -> [Float] {
        (0..<Int(project["layers"])).map { i in
            Float(min(3, max(0, project.values[Project.layerID(i)] ?? project[i % 2 == 0 ? "warm" : "cool"])))
        }
    }
}

/// A field bake in memory. It mixes the baked layers with any gains without baking again, as the tool's Compare workspace does.
struct BakedField: Sendable {
    /// What the tool's `Comparison` shows.
    struct Mix: Sendable {
        var surfaces: [Mesh] = []
        var results: [StudioKit.Measurement] = []
        let extent: Float
        let samples, boundary, sceneTriangles, heldOut: Int
        let walls: [WallSample]
    }

    let report: LightBake.Report
    private let field: Data
    private let probes: [Data]
    private let rows: [Float]
    private let cpuRows: [Float]?
    private let scene: Mesh
    private let sceneTriangles: Int
    private let origin: SIMD3<Float>
    private let extent: Float
    private let layers: Int
    private var width: Int { 6 + 3 * layers }
    var hasCPUReference: Bool { cpuRows != nil }

    init(_ bake: LightBake) throws {
        guard bake.manifest.what == .field else { throw StudioError("This bake holds no light field.") }
        let report = try bake.report()
        func bytes(_ name: String) throws -> Data { try Data(contentsOf: bake.url.appending(path: name)) }
        field = try bytes("Comparison/Field.nlight")
        guard field.withUnsafeBytes({ nl_validate($0.baseAddress, $0.count) != 0 }) else { throw StudioError("The light field is damaged.") }
        let header = field.withUnsafeBytes { $0.loadUnaligned(as: NLHeader.self) }
        let count = Int(header.layers)
        layers = count
        origin = SIMD3(header.origin.0, header.origin.1, header.origin.2)
        extent = header.extent
        probes = try ["Order2", "Visibility", "Order1"].map { try bytes("Comparison/\($0).nprobe") }
        for probe in probes {
            guard probe.withUnsafeBytes({ nl_probe_validate($0.baseAddress, $0.count) == 1 && $0.loadUnaligned(as: NLProbeHeader.self).layers == header.layers }) else {
                throw StudioError("A probe grid is damaged.")
            }
        }
        func samples(_ name: String) throws -> [Float] {
            let data = try bytes(name)
            guard data.count == report.sampleCount * (6 + 3 * count) * 4 else { throw StudioError("The light samples do not belong to this field.") }
            return data.withUnsafeBytes { raw in (0..<data.count / 4).map { raw.loadUnaligned(fromByteOffset: $0 * 4, as: Float.self) } }
        }
        rows = try samples(LightBake.rowsName)
        cpuRows = bake.manifest.cpuReference ? try samples(LightBake.cpuRowsName) : nil
        // Tracing nothing: the same triangles in the same order, with their base colors.
        let preview = try StudioKit.Engine.scenePreview(bake.project, coverage: false)
        guard let mesh = preview.surfaces.first, mesh.vertices.count == 3 * report.sampleCount, report.methods.count == 4,
              count == Int(bake.project["layers"]), report.wallSamples.allSatisfy({ (0..<report.sampleCount).contains($0.index) }) else {
            throw StudioError("The scene does not belong to this field.")
        }
        scene = mesh
        sceneTriangles = preview.sceneTriangles
        self.report = report
    }

    /// The same measurements and colors as the tool's `Engine.comparison`.
    func mix(_ project: Project, cpuReference: Bool = false, mark: Bool = false, render: Bool = true) throws -> Mix {
        let gains = LightBake.gains(project), exposure = exp2(Float(project["exposure"]))
        guard gains.count == layers else { throw StudioError("The project has another number of layers.") }
        guard let reference = cpuReference ? cpuRows : rows else { throw StudioError("This bake has no CPU reference.") }
        let count = report.sampleCount, walls = report.wallSamples.map(\.index)
        // Every seventh sample was kept out of training.
        let held = (0..<count).filter { $0 % 7 == 3 }
        let boundary = held.filter { i in
            let c = vector(rows, i * width)
            return min(simd_reduce_min(c), 1 - simd_reduce_max(c)) < 0.04
        }
        var grids = [[SIMD3<Float>]](), results = report.methods
        for method in 0..<5 {
            let start = DispatchTime.now().uptimeNanoseconds
            let rgb = try decode(method, gains, reference)
            let elapsed = Double(DispatchTime.now().uptimeNanoseconds - start) / 1000
            grids.append(rgb)
            guard method > 0 else { continue }
            func error(_ indices: [Int]) -> Double? {
                var top = 0.0, bottom = 0.0
                for i in indices {
                    top += Double(simd_length_squared(rgb[i] - grids[0][i]))
                    bottom += Double(simd_length_squared(grids[0][i]))
                }
                return bottom > 1e-12 ? top / bottom : nil
            }
            let excess = walls.reduce(0.0) { $0 + Double(max(0, simd_dot(rgb[$1] - grids[0][$1], SIMD3(0.2126, 0.7152, 0.0722)))) }
            results[method - 1].heldOut = error(held)
            results[method - 1].boundary = error(boundary)
            results[method - 1].leakSet = error(walls)
            results[method - 1].meanExcessLuminance = walls.isEmpty ? nil : excess / Double(walls.count)
            results[method - 1].microseconds = elapsed
        }
        var mix = Mix(results: results, extent: extent, samples: count, boundary: boundary.count, sceneTriangles: sceneTriangles,
                      heldOut: held.count, walls: report.wallSamples)
        guard render else { return mix }
        let corners = scene.vertices
        mix.surfaces = (0..<6).map { surface in
            var mesh = Mesh()
            for i in 0..<count {
                let color: SIMD3<Float>
                if surface == 5 {
                    let d = simd_length(grids[0][i] - grids[1][i])
                    color = SIMD3(min(1, d * 5), min(1, d), max(0, 0.25 - d))
                } else {
                    let light = (grids[surface][i] * exposure + 0.032) * corners[3 * i].color
                    color = light / (1 + light)
                }
                mesh.triangle(corners[3 * i].position, corners[3 * i + 1].position, corners[3 * i + 2].position, color)
            }
            if mark {
                for i in walls {
                    let normal = vector(rows, i * width + 3), center = (vector(rows, i * width) - 0.5) * 1.86 + normal * 0.003
                    let side = simd_normalize(simd_cross(normal, abs(normal.y) < 0.9 ? SIMD3(0, 1, 0) : SIMD3(1, 0, 0))) * 0.008
                    mesh.line(center - side, center + side, SIMD3(1, 0.38, 0.05), width: 0.009)
                }
            }
            return mesh
        }
        return mix
    }

    private func vector(_ values: [Float], _ at: Int) -> SIMD3<Float> { SIMD3(values[at], values[at + 1], values[at + 2]) }

    /// 0 is the traced reference, 1 the network, then the three probe grids.
    private func decode(_ method: Int, _ gains: [Float], _ reference: [Float]) throws -> [SIMD3<Float>] {
        var result = [SIMD3<Float>](repeating: .zero, count: report.sampleCount)
        if method == 0 {
            for i in result.indices {
                for j in gains.indices { result[i] += vector(reference, i * width + 6 + 3 * j) * gains[j] }
            }
            return result
        }
        try (method == 1 ? field : probes[method - 2]).withUnsafeBytes { data in
            var out: [Float] = [0, 0, 0]
            for i in result.indices {
                if i % 512 == 0 { try Task.checkCancellation() }
                let p = origin + vector(rows, i * width) * extent
                let point = [p.x, p.y, p.z], normal = Array(rows[(i * width + 3)..<(i * width + 6)])
                if method == 1 { nl_decode(data.baseAddress, point, normal, gains, &out) }
                else { nl_probe_decode(data.baseAddress, point, normal, gains, &out) }
                result[i] = SIMD3(out[0], out[1], out[2])
            }
        }
        return result
    }
}
