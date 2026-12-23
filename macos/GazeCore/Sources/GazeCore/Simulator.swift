import CoreGraphics
import CoreImage
import CoreVideo
import Foundation
import simd

/// A synthetic person in front of a 13-inch laptop. It exists to test the maths (head-motion handling,
/// training, filtering) without a camera. It says nothing about accuracy on real eyes.
public struct Simulator {
    public static let screen = SIMD2<Float>(1470, 956) // points
    static let screenCM = SIMD2<Float>(29.0, 18.9)
    private let face: [SIMD3<Float>]
    private var rng: SplitMix
    public var landmarkNoise: Float = 0.35 // pixels at 1080p

    public init(seed: UInt64 = 1) throws {
        guard let u = Bundle.module.url(forResource: "canonical_face", withExtension: "bin") else { throw GazeError.resource("canonical_face") }
        let f = try Data(contentsOf: u).withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        face = (0..<f.count / 3).map { SIMD3(f[$0 * 3], -f[$0 * 3 + 1], -f[$0 * 3 + 2]) }
        rng = SplitMix(seed: seed)
    }

    mutating func gauss() -> Float {
        Float((-2 * log(Double.random(in: 1e-9..<1, using: &rng))).squareRoot() * cos(2 * .pi * Double.random(in: 0..<1, using: &rng)))
    }
    public mutating func uniform(_ r: ClosedRange<Float>) -> Float { Float.random(in: r, using: &rng) }

    /// Head pose in camera space, cm: x right, y down, z away from the camera.
    public struct Head { public var offset = SIMD3<Float>(0, 4, 55), yaw: Float = 0, pitch: Float = 0, roll: Float = 0; public init() {} }

    public mutating func observe(_ target: SIMD2<Float>, head h: Head, time: TimeInterval) -> FaceObservation {
        let r = simd_quatf(angle: h.yaw, axis: [0, 1, 0]) * simd_quatf(angle: h.pitch, axis: [1, 0, 0]) * simd_quatf(angle: h.roll, axis: [0, 0, 1])
        // The screen hangs below the camera in the camera plane. Image x equals camera x (not mirrored), so the
        // person's right (image left) is the right half of the screen.
        let spot = SIMD3<Float>(-(target.x / Self.screen.x - 0.5) * Self.screenCM.x, target.y / Self.screen.y * Self.screenCM.y + 1, 0)
        let f: Float = 1450, px = f / h.offset.z
        let base = SIMD3<Float>(960 + h.offset.x * px, 540 + h.offset.y * px, 0)
        var pts = face, patches: [Float] = []
        for (o, i, ups, lows) in [(33, 133, [159, 158, 160], [145, 153, 144]), (263, 362, [386, 385, 387], [374, 380, 373])] {
            let mid = (face[o] + face[i]) / 2, centre = mid + SIMD3(0, 0, 1.0)
            let world = h.offset + r.act(centre), d = simd_normalize(r.inverse.act(spot - world))
            let iris = centre + 1.2 * d
            for k in ups { pts[k].y += 0.45 * (iris.y - mid.y) }
            for k in lows { pts[k].y += 0.2 * (iris.y - mid.y) }
            pts += [iris, iris + [0.58, 0, 0], iris + [0, -0.58, 0], iris - [0.58, 0, 0], iris + [0, 0.58, 0]]
            let w = simd_distance(face[o], face[i]), sx = (iris.x - mid.x) / w, sy = (iris.y - mid.y) / w
            for row in 0..<FaceTracker.patchRows { for c in 0..<FaceTracker.patchColumns {
                let x = (Float(c) + 0.5 - 16) * 1.5 / 32 - sx, y = (Float(row) + 0.5 - 8) * 1.5 / 32 - sy
                patches.append((hypot(x, y) < 0.19 ? -1.8 : 0.4) + 0.35 * gauss())
            } }
        }
        let n = landmarkNoise
        let lm = pts.map { p in r.act(p) * px + base + SIMD3(gauss(), gauss(), 2 * gauss()) * n }
        return FaceObservation(landmarks: lm, blendshapes: [Float](repeating: 0, count: 52), eyePatches: patches, imageSize: [1920, 1080], time: time)
    }
}

public enum PixelBuffers {
    /// Camera-format (420v) copy of an image, for tests and benchmarks.
    public static func camera(from image: CGImage, width: Int? = nil, height: Int? = nil) -> CVPixelBuffer? {
        let w = width ?? image.width, h = height ?? image.height
        var pb: CVPixelBuffer?
        CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &pb)
        guard let pb else { return nil }
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        let k = min(CGFloat(w) / CGFloat(image.width), CGFloat(h) / CGFloat(image.height))
        let img = CIImage(cgImage: image).transformed(by: .init(scaleX: k, y: k)).composited(over: CIImage(color: .gray)).cropped(to: CGRect(x: 0, y: 0, width: w, height: h))
        CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()]).render(img, to: pb)
        return pb
    }
}
