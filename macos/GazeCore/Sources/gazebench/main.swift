import Foundation
import GazeCore
import ImageIO
import simd

// gazebench <photo>          face pipeline latency
// gazebench --simulate       model contest on synthetic people with head movement
func ms(_ body: () throws -> Void) rethrows -> Double { let t = DispatchTime.now().uptimeNanoseconds; try body(); return Double(DispatchTime.now().uptimeNanoseconds - t) / 1e6 }

let args = CommandLine.arguments
if args.contains("--simulate") {
    for person in 1...3 {
        var sim = try Simulator(seed: UInt64(person)); let fx = try FeatureExtractor()
        func record(_ n: Int, _ frames: Int, first: Int) -> [LabeledSample] {
            (0..<n).flatMap { g -> [LabeledSample] in
                let t = SIMD2(sim.uniform(60...1410), sim.uniform(60...900))
                var h = Simulator.Head()
                h.offset += SIMD3(sim.uniform(-4...4), sim.uniform(-2...2), sim.uniform(-5...5)); h.yaw = sim.uniform(-0.2...0.2); h.pitch = sim.uniform(-0.12...0.12); h.roll = sim.uniform(-0.06...0.06)
                return (0..<frames).map { LabeledSample(sample: fx.extract(sim.observe(t, head: h, time: Double($0) / 30)), target: t, group: first + g) }
            }
        }
        let train = record(32, 25, first: 0), test = record(40, 15, first: 1000)
        var m: PersonalModel!
        let secs = try ms { m = try PersonalModel.train(train) } / 1000
        let err = test.map { simd_distance(m.predict($0.sample), $0.target) }.sorted()
        print("person \(person): trained in \(String(format: "%.2f", secs))s, winner: \(m.spec.family.rawValue)")
        for e in m.contest { print("   \(e.family): \(Int(e.medianError)) pt") }
        print("   unseen dots: median \(Int(err[err.count / 2])) pt, p90 \(Int(err[err.count * 9 / 10])) pt, predict \(String(format: "%.3f", ms { for s in test { _ = m.predict(s.sample) } } / Double(test.count))) ms")
    }
} else if args.count > 1, let src = CGImageSourceCreateWithURL(URL(fileURLWithPath: args[1]) as CFURL, nil), let img = CGImageSourceCreateImageAtIndex(src, 0, nil),
          let pb = PixelBuffers.camera(from: img, width: 1920, height: 1080) {
    let tracker = try FaceTracker(), fx = try FeatureExtractor()
    var t = 0.0
    print("first frame (search + 2 passes): \(String(format: "%.1f", try ms { _ = try tracker.process(pb, time: t) })) ms")
    var s: [Double] = []
    for _ in 0..<200 { t += 1.0 / 30; s.append(try ms { if let o = try tracker.process(pb, time: t) { _ = fx.extract(o) } else { print("no face") } }); usleep(5000) }
    s.sort(); print("tracking: median \(String(format: "%.2f", s[100])) ms, p95 \(String(format: "%.2f", s[190])) ms per frame")
} else { print("usage: gazebench <photo> | --simulate") }
