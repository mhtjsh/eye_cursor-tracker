import CoreVideo
import Foundation
import simd

/// Reads a rotated square/rectangle straight out of a 420v camera buffer.
/// Only the pixels that are needed are touched, so a 1080p frame costs well under a millisecond
/// and never goes through the GPU.
struct FrameSampler {
    let width: Int, height: Int
    private let y: UnsafePointer<UInt8>, uv: UnsafePointer<UInt8>
    private let yStride: Int, uvStride: Int

    /// The pixel buffer must stay locked for the lifetime of the sampler.
    init?(locked pb: CVPixelBuffer) {
        guard CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
              let yb = CVPixelBufferGetBaseAddressOfPlane(pb, 0), let cb = CVPixelBufferGetBaseAddressOfPlane(pb, 1) else { return nil }
        width = CVPixelBufferGetWidth(pb); height = CVPixelBufferGetHeight(pb)
        y = UnsafePointer(yb.assumingMemoryBound(to: UInt8.self)); uv = UnsafePointer(cb.assumingMemoryBound(to: UInt8.self))
        yStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 0); uvStride = CVPixelBufferGetBytesPerRowOfPlane(pb, 1)
    }

    @inline(__always) func luma(_ px: Float, _ py: Float) -> Float {
        let fx = min(max(px - 0.5, 0), Float(width - 1) - 0.001), fy = min(max(py - 0.5, 0), Float(height - 1) - 0.001)
        let x0 = Int(fx), y0 = Int(fy), ax = fx - Float(x0), ay = fy - Float(y0)
        let r0 = y + y0 * yStride + x0, r1 = r0 + yStride
        let top = Float(r0[0]) * (1 - ax) + Float(r0[1]) * ax, bottom = Float(r1[0]) * (1 - ax) + Float(r1[1]) * ax
        return top * (1 - ay) + bottom * ay
    }

    /// Fill a 32BGRA buffer with the rotated square `roi`. Out-of-frame pixels are black, like MediaPipe.
    func drawBGRA(_ roi: FaceROI, into out: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(out, [])
        defer { CVPixelBufferUnlockBaseAddress(out, []) }
        let n = CVPixelBufferGetWidth(out), stride = CVPixelBufferGetBytesPerRow(out)
        let base = CVPixelBufferGetBaseAddress(out)!.assumingMemoryBound(to: UInt8.self)
        let c = cos(roi.rotation), s = sin(roi.rotation), step = roi.size / Float(n), half = roi.size / 2
        for v in 0..<n {
            var row = base + v * stride
            let oy = (Float(v) + 0.5) * step - half
            for u in 0..<n {
                let ox = (Float(u) + 0.5) * step - half
                let px = roi.center.x + ox * c - oy * s, py = roi.center.y + ox * s + oy * c
                if px < 0 || py < 0 || px >= Float(width) || py >= Float(height) {
                    row[0] = 0; row[1] = 0; row[2] = 0; row[3] = 255
                } else {
                    let l = 1.164 * (luma(px, py) - 16)
                    let k = uv + min(Int(py) / 2, height / 2 - 1) * uvStride + min(Int(px) / 2, width / 2 - 1) * 2
                    let cb = Float(k[0]) - 128, cr = Float(k[1]) - 128 // BT.709
                    row[0] = UInt8(min(max(l + 2.112 * cb, 0), 255))
                    row[1] = UInt8(min(max(l - 0.213 * cb - 0.533 * cr, 0), 255))
                    row[2] = UInt8(min(max(l + 1.793 * cr, 0), 255))
                    row[3] = 255
                }
                row += 4
            }
        }
    }

    /// Eye thumbnail aligned to the eye corners, contrast-normalised so room brightness mostly cancels out.
    func eyePatch(from a: SIMD2<Float>, to b: SIMD2<Float>, columns: Int, rows: Int) -> [Float] {
        let axis = b - a, w = max(simd_length(axis), 1), ex = axis / w, ey = SIMD2(-ex.y, ex.x), mid = (a + b) / 2
        let cell = 1.5 * w / Float(columns), sub: [Float] = [-0.33, 0, 0.33]
        var out = [Float](repeating: 0, count: columns * rows)
        for r in 0..<rows {
            for c in 0..<columns {
                var acc: Float = 0
                for sy in sub { for sx in sub {
                    let p = mid + ex * ((Float(c) + 0.5 + sx - Float(columns) / 2) * cell) + ey * ((Float(r) + 0.5 + sy - Float(rows) / 2) * cell)
                    acc += luma(p.x, p.y)
                } }
                out[r * columns + c] = acc / 9
            }
        }
        let n = Float(out.count), mean = out.reduce(0, +) / n
        let sd = max((out.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / n).squareRoot(), 2)
        return out.map { ($0 - mean) / sd }
    }
}

/// Rotated square region of the frame that contains the face, in pixels.
public struct FaceROI: Equatable, Sendable {
    public var center: SIMD2<Float>, size: Float, rotation: Float
}
