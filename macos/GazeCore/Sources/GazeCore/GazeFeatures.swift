import Foundation
import simd

/// What the personal model sees for one camera frame.
public struct GazeSample: Codable, Sendable {
    public var head: [Float]      // head pose: 3 rotation, 2 position, 1 distance
    public var eyes: [Float]      // iris position in the head's own frame, eyelids, gaze blendshapes
    public var patches: [Float]   // eye thumbnails
    public var openness: Float
    public var geometry: [Float] { head + eyes }
}

public final class FeatureExtractor {
    /// Points that move with the skull rather than with expressions.
    static let rigid = [33, 133, 362, 263, 168, 6, 197, 195, 5, 4, 10, 151, 9, 8, 127, 356, 234, 454, 109, 338, 67, 297, 54, 284]
    private let model: [SIMD3<Float>]

    public init() throws {
        guard let u = Bundle.module.url(forResource: "canonical_face", withExtension: "bin"), let d = try? Data(contentsOf: u) else { throw GazeError.resource("canonical_face") }
        let f = d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
        // The canonical face is y-up / z-towards-viewer; the image is y-down / z-away.
        model = (0..<f.count / 3).map { SIMD3(f[$0 * 3], -f[$0 * 3 + 1], -f[$0 * 3 + 2]) }
    }

    /// Best-fitting rotation, scale and position of the head (Horn's quaternion method).
    func pose(_ lm: [SIMD3<Float>]) -> (r: simd_quatf, s: Float, t: SIMD3<Float>) {
        let a = Self.rigid.map { model[$0] }, b = Self.rigid.map { lm[$0] }, n = Float(a.count)
        let ca = a.reduce(.zero, +) / n, cb = b.reduce(.zero, +) / n
        var m = simd_float3x3(), va: Float = 0, vb: Float = 0
        for (p, q) in zip(a, b) {
            let x = p - ca, y = q - cb
            m += simd_float3x3(columns: (x * y.x, x * y.y, x * y.z)) // m[col=y][row=x]
            va += simd_length_squared(x); vb += simd_length_squared(y)
        }
        let sxx = m[0][0], syx = m[0][1], szx = m[0][2], sxy = m[1][0], syy = m[1][1], szy = m[1][2], sxz = m[2][0], syz = m[2][1], szz = m[2][2]
        let k = simd_float4x4(rows: [
            SIMD4(sxx + syy + szz, syz - szy, szx - sxz, sxy - syx),
            SIMD4(syz - szy, sxx - syy - szz, sxy + syx, szx + sxz),
            SIMD4(szx - sxz, sxy + syx, -sxx + syy - szz, syz + szy),
            SIMD4(sxy - syx, szx + sxz, syz + szy, -sxx - syy + szz)])
        // Power iteration on a shifted matrix; the shift makes the wanted eigenvalue the dominant one.
        let shift = (va * vb).squareRoot() * 1.01 + 1e-6, kk = k + simd_float4x4(diagonal: SIMD4(repeating: shift))
        var v = SIMD4<Float>(1, 0.01, 0.01, 0.01)
        for _ in 0..<60 { v = simd_normalize(kk * v) }
        let q = simd_quatf(ix: v.y, iy: v.z, iz: v.w, r: v.x), s = (vb / va).squareRoot()
        return (q, s, cb - s * q.act(ca))
    }

    public func extract(_ o: FaceObservation) -> GazeSample {
        let lm = o.landmarks, p = pose(lm), inv = p.r.inverse
        func local(_ i: Int) -> SIMD3<Float> { inv.act(lm[i] - p.t) / p.s }
        func mean(_ r: ClosedRange<Int>) -> SIMD3<Float> { r.map(local).reduce(.zero, +) / Float(r.count) }

        let q = p.r.real < 0 ? simd_quatf(vector: -p.r.vector) : p.r
        let head: [Float] = [2 * q.imag.x, 2 * q.imag.y, 2 * q.imag.z,
                             (p.t.x - o.imageSize.x / 2) / o.imageSize.x, (p.t.y - o.imageSize.y / 2) / o.imageSize.x,
                             o.imageSize.x / (p.s * 100)]
        var eyes: [Float] = [], open: Float = 0
        for (iris, outer, inner, up, low) in [(468...472, 33, 133, [159, 158, 160], [145, 153, 144]), (473...477, 263, 362, [386, 385, 387], [374, 380, 373])] {
            let c = mean(iris), a = local(outer), b = local(inner), mid = (a + b) / 2, w = simd_length(a - b)
            let u = up.map { local($0).y }.reduce(0, +) / 3, l = low.map { local($0).y }.reduce(0, +) / 3
            eyes += [(c.x - mid.x) / w, (c.y - mid.y) / w, (u - mid.y) / w, (l - mid.y) / w, (c.y - u) / w]
            open += (l - u) / w / 2
        }
        eyes += o.blendshapes[11...18].map { $0 }  // eyeLook{Down,In,Out,Up}{Left,Right}
        eyes += [o.blendshapes[19], o.blendshapes[20]]
        return GazeSample(head: head, eyes: eyes, patches: o.eyePatches, openness: open)
    }
}
