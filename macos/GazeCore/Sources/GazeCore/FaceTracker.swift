import CoreML
import CoreVideo
import Foundation
import simd
import Vision

public struct FaceObservation: Sendable {
    /// 478 points in frame pixels (x right, y down, z towards the scene, same scale as x).
    public var landmarks: [SIMD3<Float>]
    /// 52 ARKit-style expression scores.
    public var blendshapes: [Float]
    /// Two contrast-normalised eye thumbnails, back to back.
    public var eyePatches: [Float]
    public var imageSize: SIMD2<Float>
    public var time: TimeInterval
}

public enum GazeError: LocalizedError {
    case resource(String), notEnoughData(String)
    public var errorDescription: String? {
        switch self {
        case .resource(let n): "Missing app resource: \(n)"
        case .notEnoughData(let m): m
        }
    }
}

/// Face + iris landmarks on the Neural Engine. Not thread-safe: use from one queue.
public final class FaceTracker {
    public static let patchColumns = 32, patchRows = 16
    static let blendInputs = [0,1,4,5,6,7,8,10,13,14,17,21,33,37,39,40,46,52,53,54,55,58,61,63,65,66,67,70,78,80,81,82,84,87,88,91,93,95,103,105,107,109,127,132,133,136,144,145,146,148,149,150,152,153,154,155,157,158,159,160,161,162,163,168,172,173,176,178,181,185,191,195,197,234,246,249,251,263,267,269,270,276,282,283,284,285,288,291,293,295,296,297,300,308,310,311,312,314,317,318,321,323,324,332,334,336,338,356,361,362,365,373,374,375,377,378,379,380,381,382,384,385,386,387,388,389,390,397,398,400,402,405,409,415,454,466,468,469,470,471,472,473,474,475,476,477]

    private let mesh: MLModel, blend: MLModel
    private let crop: CVPixelBuffer
    private let blendInput: MLMultiArray
    private var roi: FaceROI?
    private var lastDetection: TimeInterval = -.infinity

    public init() throws {
        func load(_ name: String, _ units: MLComputeUnits) throws -> MLModel {
            guard let url = Bundle.module.url(forResource: name, withExtension: "mlmodelc") else { throw GazeError.resource(name) }
            let c = MLModelConfiguration()
            c.computeUnits = units
            return try MLModel(contentsOf: url, configuration: c)
        }
        mesh = try load("FaceMesh", .cpuAndNeuralEngine)
        blend = try load("Blendshapes", .cpuOnly)
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, 256, 256, kCVPixelFormatType_32BGRA, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        guard let pb else { throw GazeError.resource("pixel buffer") }
        crop = pb
        blendInput = try MLMultiArray(shape: [1, 146, 2], dataType: .float32)
    }

    public func reset() { roi = nil; lastDetection = -.infinity }

    /// Returns nil when no face is visible.
    public func process(_ frame: CVPixelBuffer, time: TimeInterval) throws -> FaceObservation? {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        guard let sampler = FrameSampler(locked: frame) else { throw GazeError.resource("unsupported camera format") }

        var points: [SIMD3<Float>]?
        if let r = roi { points = try runMesh(sampler, r) }
        if points == nil {
            roi = nil
            guard time - lastDetection > 0.25 else { return nil } // searching is the expensive part, so ration it
            lastDetection = time
            guard let found = try detect(frame) else { return nil }
            guard let rough = try runMesh(sampler, found) else { return nil }
            points = try runMesh(sampler, Self.roi(around: rough)) // second pass on a well-centred crop
        }
        guard let lm = points else { return nil }
        roi = Self.roi(around: lm)

        blendInput.withUnsafeMutableBufferPointer(ofType: Float.self) { p, _ in
            for (i, k) in Self.blendInputs.enumerated() { p[i * 2] = lm[k].x; p[i * 2 + 1] = lm[k].y }
        }
        let scores = try blend.prediction(from: MLDictionaryFeatureProvider(dictionary: ["points": blendInput]))
        let b = Self.floats(scores.featureValue(for: "scores")!.multiArrayValue!)

        func xy(_ i: Int) -> SIMD2<Float> { SIMD2(lm[i].x, lm[i].y) }
        let patches = sampler.eyePatch(from: xy(33), to: xy(133), columns: Self.patchColumns, rows: Self.patchRows)
            + sampler.eyePatch(from: xy(362), to: xy(263), columns: Self.patchColumns, rows: Self.patchRows)
        return FaceObservation(landmarks: lm, blendshapes: b, eyePatches: patches,
                               imageSize: SIMD2(Float(sampler.width), Float(sampler.height)), time: time)
    }

    private func detect(_ frame: CVPixelBuffer) throws -> FaceROI? {
        let req = VNDetectFaceRectanglesRequest()
        try VNImageRequestHandler(cvPixelBuffer: frame, orientation: .up).perform([req])
        // The person at the laptop is the biggest face.
        guard let f = req.results?.max(by: { $0.boundingBox.width < $1.boundingBox.width }) else { return nil }
        let w = Float(CVPixelBufferGetWidth(frame)), h = Float(CVPixelBufferGetHeight(frame)), b = f.boundingBox
        return FaceROI(center: SIMD2(Float(b.midX) * w, (1 - Float(b.midY)) * h),
                       size: max(Float(b.width) * w, Float(b.height) * h) * 1.5, rotation: 0)
    }

    private func runMesh(_ s: FrameSampler, _ r: FaceROI) throws -> [SIMD3<Float>]? {
        s.drawBGRA(r, into: crop)
        let out = try mesh.prediction(from: MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: crop)]))
        guard let p = out.featureValue(for: "presence")?.multiArrayValue, p[0].floatValue > 0, // a logit: >0 is >50 %
              let arr = out.featureValue(for: "landmarks")?.multiArrayValue else { return nil }
        let v = Self.floats(arr), k = r.size / 256, c = cos(r.rotation), sn = sin(r.rotation)
        return (0..<478).map { i in
            let x = (v[i * 3] - 128) * k, y = (v[i * 3 + 1] - 128) * k
            return SIMD3(r.center.x + x * c - y * sn, r.center.y + x * sn + y * c, v[i * 3 + 2] * k)
        }
    }

    static func roi(around lm: [SIMD3<Float>]) -> FaceROI {
        let eye = lm[263] - lm[33], rot = atan2(eye.y, eye.x), c = cos(-rot), s = sin(-rot)
        var lo = SIMD2<Float>(repeating: .infinity), hi = -lo
        for p in lm { let q = SIMD2(p.x * c - p.y * s, p.x * s + p.y * c); lo = simd_min(lo, q); hi = simd_max(hi, q) }
        let m = (lo + hi) / 2
        return FaceROI(center: SIMD2(m.x * cos(rot) - m.y * sin(rot), m.x * sin(rot) + m.y * cos(rot)),
                       size: max(hi.x - lo.x, hi.y - lo.y) * 1.5, rotation: rot)
    }

    static func floats(_ a: MLMultiArray) -> [Float] {
        if a.dataType == .float32 { return a.withUnsafeBufferPointer(ofType: Float.self) { Array($0) } }
        return (0..<a.count).map { a[$0].floatValue }
    }
}
