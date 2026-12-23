import Accelerate
import Foundation
import simd

/// One labelled camera frame: the person was looking at `target` (points, display-relative).
public struct LabeledSample: Codable, Sendable {
    public var sample: GazeSample, target: SIMD2<Float>
    /// Frames recorded while looking at the same dot share a group. Accuracy is only ever measured
    /// on groups the model has not seen; splitting by frame would leak near-duplicates.
    public var group: Int
    public init(sample: GazeSample, target: SIMD2<Float>, group: Int) { self.sample = sample; self.target = target; self.group = group }
}

/// A model family + hyper-parameters entered in the contest.
public struct ModelSpec: Codable, Sendable, Equatable {
    public enum Family: String, Codable, Sendable, CaseIterable {
        case linear = "Straight-line fit"                // the kind of model version 1 of this project used
        case geometry = "Curved 3D geometry"             // linear + RBF on head pose and iris
        case appearance = "3D geometry + eye appearance" // …plus RBF on the eye images
    }
    public var family: Family, noise: Float, geoScale: Float, geoWeight: Float, patchScale: Float, patchWeight: Float

    static let contest: [ModelSpec] = {
        var s: [ModelSpec] = [0.001, 0.01, 0.1, 1].map { .init(family: .linear, noise: $0, geoScale: 1, geoWeight: 0, patchScale: 1, patchWeight: 0) }
        for n: Float in [0.003, 0.02, 0.1, 0.5] { for g: Float in [1.5, 4, 12] { for w: Float in [1, 8] {
            s.append(.init(family: .geometry, noise: n, geoScale: g, geoWeight: w, patchScale: 1, patchWeight: 0))
            if n > 0.01 { for (ps, pw) in [(0.8, 0.15), (0.8, 1), (2.5, 1)] as [(Float, Float)] {
                s.append(.init(family: .appearance, noise: n, geoScale: g, geoWeight: w, patchScale: ps, patchWeight: pw))
            } }
        } } }
        return s
    }()
}

public struct ContestEntry: Codable, Sendable { public var family: String; public var medianError: Float }

/// Gaussian-process style regressor trained on one person's calibration, on device, in about a second.
public struct PersonalModel: Codable, Sendable {
    public private(set) var spec: ModelSpec
    public private(set) var contest: [ContestEntry]
    private var geoMean: [Float], geoStd: [Float], geoUnit: Float, patchUnit: Float
    private var geo: [Float], patch: [Float], alpha: [Float], center: SIMD2<Float>
    private var count: Int, geoDim: Int, patchDim: Int

    static let maxTraining = 900

    public static func train(_ data: [LabeledSample], folds: Int = 5) throws -> PersonalModel {
        let clean = dropBlinks(data)
        let groups = Array(Set(clean.map(\.group))).sorted()
        guard clean.count >= 60, groups.count >= 6 else {
            throw GazeError.notEnoughData("I couldn't see your eyes clearly for long enough. Face a light source, move a little closer and try again.")
        }
        let keep = clean.count <= maxTraining ? clean : (0..<maxTraining).map { clean[$0 * clean.count / maxTraining] }
        let set = Prepared(keep)

        // Deterministic shuffle of whole groups into folds.
        var rng = SplitMix(seed: 7), order = groups
        order.shuffle(using: &rng)
        let foldOf = Dictionary(uniqueKeysWithValues: order.enumerated().map { ($1, $0 % folds) })
        let fold = keep.map { foldOf[$0.group]! }

        var scores = [Float](repeating: .infinity, count: ModelSpec.contest.count)
        scores.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out
            // Half the cores at most: the Mac should stay responsive while this runs.
            let lanes = max(1, min(4, ProcessInfo.processInfo.activeProcessorCount / 2))
            DispatchQueue.concurrentPerform(iterations: lanes) { lane in
                for i in stride(from: lane, to: ModelSpec.contest.count, by: lanes) {
                    out[i] = set.crossValidate(ModelSpec.contest[i], fold: fold, folds: folds)
                }
            }
        }
        let best = scores.indices.min { scores[$0] < scores[$1] }!
        let entries = ModelSpec.Family.allCases.map { f in
            ContestEntry(family: f.rawValue, medianError: scores.indices.filter { ModelSpec.contest[$0].family == f }.map { scores[$0] }.min()!)
        }
        let spec = ModelSpec.contest[best], n = keep.count
        guard let a = set.solve(spec, rows: Array(0..<n)) else { throw GazeError.notEnoughData("Training failed. Please calibrate again.") }
        return PersonalModel(spec: spec, contest: entries, geoMean: set.mean, geoStd: set.std, geoUnit: set.geoUnit, patchUnit: set.patchUnit,
                             geo: set.geo, patch: spec.family == .appearance ? set.patch : [], alpha: a.alpha, center: a.center,
                             count: n, geoDim: set.gd, patchDim: set.pd)
    }

    public func predict(_ s: GazeSample) -> SIMD2<Float> {
        var g = s.geometry
        for i in 0..<geoDim { g[i] = min(max((g[i] - geoMean[i]) / geoStd[i], -6), 6) }
        var k = [Float](repeating: 0, count: count)
        cblas_sgemv(CblasRowMajor, CblasNoTrans, Int32(count), Int32(geoDim), 1 / Float(geoDim), geo, Int32(geoDim), g, 1, 0, &k, 1)
        if spec.family != .linear {
            for i in 0..<count {
                var d: Float = 0
                geo.withUnsafeBufferPointer { vDSP_distancesq($0.baseAddress! + i * geoDim, 1, g, 1, &d, vDSP_Length(geoDim)) }
                k[i] += spec.geoWeight * exp(-d / (geoUnit * spec.geoScale))
                if spec.family == .appearance {
                    patch.withUnsafeBufferPointer { vDSP_distancesq($0.baseAddress! + i * patchDim, 1, s.patches, 1, &d, vDSP_Length(patchDim)) }
                    k[i] += spec.patchWeight * exp(-d / (patchUnit * spec.patchScale))
                }
            }
        }
        return center + SIMD2(cblas_sdot(Int32(count), k, 1, alpha, 1),
                              alpha.withUnsafeBufferPointer { cblas_sdot(Int32(count), k, 1, $0.baseAddress! + count, 1) })
    }

    /// Frames where the lids are much lower than this person's normal are blinks, not gaze.
    static func dropBlinks(_ d: [LabeledSample]) -> [LabeledSample] {
        guard !d.isEmpty else { return d }
        let limit = d.map(\.sample.openness).sorted()[d.count / 2] * 0.5
        return d.filter { $0.sample.openness > limit }
    }

    /// Pairwise distances are computed once and shared by every contest entry.
    private struct Prepared: @unchecked Sendable {
        let n: Int, gd: Int, pd: Int
        var mean: [Float], std: [Float], geo: [Float], patch: [Float], y: [SIMD2<Float>]
        var dot: [Float], geoDist: [Float], patchDist: [Float], geoUnit: Float, patchUnit: Float, groups: [Int]

        init(_ d: [LabeledSample]) {
            let n = d.count, gd = d[0].sample.geometry.count, pd = d[0].sample.patches.count
            let raw = d.map(\.sample.geometry)
            var mean = [Float](repeating: 0, count: gd), std = mean
            for j in 0..<gd {
                let c = raw.map { $0[j] }
                vDSP_normalize(c, 1, nil, 1, &mean[j], &std[j], vDSP_Length(n))
                std[j] = max(std[j], 1e-4)
            }
            var geo: [Float] = []; geo.reserveCapacity(n * gd)
            for r in raw { for j in 0..<gd { geo.append(min(max((r[j] - mean[j]) / std[j], -6), 6)) } }
            func gram(_ x: [Float], _ dim: Int) -> [Float] {
                var g = [Float](repeating: 0, count: n * n)
                cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasTrans, Int32(n), Int32(n), Int32(dim), 1, x, Int32(dim), x, Int32(dim), 0, &g, Int32(n))
                return g
            }
            func dist(_ g: [Float]) -> ([Float], Float) {
                var o = g
                for i in 0..<n { for j in 0..<n { o[i * n + j] = max(g[i * n + i] + g[j * n + j] - 2 * g[i * n + j], 0) } }
                let some = stride(from: 1, to: n * n, by: 97).map { o[$0] }.sorted()
                return (o, max(some[some.count / 2], 1e-3))
            }
            let gg = gram(geo, gd), patch = d.flatMap(\.sample.patches)
            self.n = n; self.gd = gd; self.pd = pd
            self.mean = mean; self.std = std; self.geo = geo; self.patch = patch
            y = d.map(\.target); groups = d.map(\.group)
            dot = gg.map { $0 / Float(gd) }
            (geoDist, geoUnit) = dist(gg)
            (patchDist, patchUnit) = dist(gram(patch, pd))
        }

        @inline(__always) func kernel(_ s: ModelSpec, _ i: Int, _ j: Int) -> Float {
            let e = i * n + j
            switch s.family {
            case .linear: return dot[e]
            case .geometry: return dot[e] + s.geoWeight * exp(-geoDist[e] / (geoUnit * s.geoScale))
            case .appearance: return dot[e] + s.geoWeight * exp(-geoDist[e] / (geoUnit * s.geoScale)) + s.patchWeight * exp(-patchDist[e] / (patchUnit * s.patchScale))
            }
        }

        func solve(_ s: ModelSpec, rows: [Int]) -> (alpha: [Float], center: SIMD2<Float>)? {
            let m = rows.count, c = rows.map { y[$0] }.reduce(.zero, +) / Float(m)
            var k = [Double](repeating: 0, count: m * m), b = [Double](repeating: 0, count: m * 2)
            for a in 0..<m {
                for q in 0...a { let v = Double(kernel(s, rows[a], rows[q])); k[a * m + q] = v; k[q * m + a] = v }
                k[a * m + a] += Double(s.noise) + 1e-6
                b[a] = Double(y[rows[a]].x - c.x); b[m + a] = Double(y[rows[a]].y - c.y)
            }
            var uplo: CChar = 76, nn = __CLPK_integer(m), rhs: __CLPK_integer = 2, lda = nn, ldb = nn, info: __CLPK_integer = 0
            dposv_(&uplo, &nn, &rhs, &k, &lda, &b, &ldb, &info)
            return info == 0 ? (b.map(Float.init), c) : nil
        }

        /// Mean over unseen dots of the median frame error on that dot, in points.
        func crossValidate(_ s: ModelSpec, fold: [Int], folds: Int) -> Float {
            var err: [Int: [Float]] = [:]
            for f in 0..<folds {
                let tr = (0..<n).filter { fold[$0] != f }, te = (0..<n).filter { fold[$0] == f }
                guard let a = solve(s, rows: tr) else { return .infinity }
                for t in te {
                    var p = a.center
                    for (q, r) in tr.enumerated() { let k = kernel(s, t, r); p += k * SIMD2(a.alpha[q], a.alpha[tr.count + q]) }
                    err[groups[t], default: []].append(simd_distance(p, y[t]))
                }
            }
            return err.values.map { $0.sorted()[$0.count / 2] }.reduce(0, +) / Float(err.count)
        }
    }
}

struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
