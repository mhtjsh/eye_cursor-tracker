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
        // 16.16 fixed point: this runs 30 times a second, so it has to be cheap even on an efficiency core.
        let one: Float = 65536, step = roi.size / Float(n), half = (Float(n) / 2 - 0.5) * step
        let c = cos(roi.rotation), s = sin(roi.rotation), dx = Int(c * step * one), dy = Int(s * step * one)
        let maxX = (width - 1) << 16, maxY = (height - 1) << 16
        for v in 0..<n {
            var o = base + v * stride
            let oy = Float(v) * step - half
            var x = Int((roi.center.x - half * c - oy * s - 0.5) * one), y0 = Int((roi.center.y - half * s + oy * c - 0.5) * one)
            for _ in 0..<n {
                if x < 0 || y0 < 0 || x >= maxX || y0 >= maxY {
                    o[0] = 0; o[1] = 0; o[2] = 0; o[3] = 255
                } else {
                    let px = x >> 16, py = y0 >> 16, ax = (x >> 8) & 255, ay = (y0 >> 8) & 255
                    let r0 = y + (py &* yStride &+ px), r1 = r0 + yStride
                    let top = Int(r0[0]) &* (256 &- ax) &+ Int(r0[1]) &* ax, low = Int(r1[0]) &* (256 &- ax) &+ Int(r1[1]) &* ax
                    let l = ((top &* (256 &- ay) &+ low &* ay) &- (16 << 16)) &* 298 // BT.709, scaled by 2^24
                    let k = uv + ((py >> 1) &* uvStride &+ (px & ~1)), cb = (Int(k[0]) &- 128) << 16, cr = (Int(k[1]) &- 128) << 16
                    o[0] = UInt8(clamping: (l &+ 541 &* cb) >> 24)
                    o[1] = UInt8(clamping: (l &- 55 &* cb &- 136 &* cr) >> 24)
                    o[2] = UInt8(clamping: (l &+ 459 &* cr) >> 24)
                    o[3] = 255
                }
                x &+= dx; y0 &+= dy; o += 4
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
