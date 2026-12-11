// Is there a Metal device, and does a compute kernel run on it correctly?
import Foundation
import Metal

func emit(_ object: [String: Any]) {
    let data = try! JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys])
    print(String(data: data, encoding: .utf8)!)
}
let devices = MTLCopyAllDevices()
guard let device = MTLCreateSystemDefaultDevice() else {
    emit(["metal_device": NSNull(), "all_devices": devices.count])
    exit(0)
}
var info: [String: Any] = [
    "all_devices": devices.count,
    "name": device.name,
    "unified_memory": device.hasUnifiedMemory,
    "low_power": device.isLowPower,
    "recommended_max_working_set_mb": Int(device.recommendedMaxWorkingSetSize / 1_048_576),
    "max_buffer_length_mb": device.maxBufferLength / 1_048_576,
    "family_apple7": device.supportsFamily(.apple7),
    "family_apple8": device.supportsFamily(.apple8),
    "family_apple9": device.supportsFamily(.apple9),
    "family_metal3": device.supportsFamily(.metal3),
]
let source = """
#include <metal_stdlib>
using namespace metal;
kernel void fma_loop(device const float* a [[buffer(0)]], device float* c [[buffer(1)]],
                     uint i [[thread_position_in_grid]]) {
    float x = a[i];
    for (int k = 0; k < 256; k++) { x = fma(x, 0.999f, 0.001f); }
    c[i] = x;
}
"""
do {
    let library = try device.makeLibrary(source: source, options: nil)
    let pipeline = try device.makeComputePipelineState(function: library.makeFunction(name: "fma_loop")!)
    let n = 1 << 22
    let input = (0..<n).map { Float($0 % 1000) / 1000 }
    let a = device.makeBuffer(bytes: input, length: n * 4, options: .storageModeShared)!
    let c = device.makeBuffer(length: n * 4, options: .storageModeShared)!
    let queue = device.makeCommandQueue()!
    var seconds = [Double]()
    for _ in 0..<6 {
        let buffer = queue.makeCommandBuffer()!
        let encoder = buffer.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(a, offset: 0, index: 0)
        encoder.setBuffer(c, offset: 0, index: 1)
        encoder.dispatchThreads(MTLSize(width: n, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: pipeline.maxTotalThreadsPerThreadgroup, height: 1, depth: 1))
        encoder.endEncoding()
        let start = Date()
        buffer.commit()
        buffer.waitUntilCompleted()
        seconds.append(Date().timeIntervalSince(start))
        if let error = buffer.error { info["kernel_error"] = "\(error)" }
    }
    let out = c.contents().bindMemory(to: Float.self, capacity: n)
    var worst: Float = 0
    for i in stride(from: 0, to: n, by: 997) {
        var x = input[i]
        for _ in 0..<256 { x = fmaf(x, 0.999, 0.001) }
        worst = max(worst, abs(out[i] - x))
    }
    // Round trip of a tiny command buffer, as each decoding step waits on one:
    // on a virtual GPU this overhead, not throughput, can dominate.
    var trips = [Double]()
    for _ in 0..<300 {
        let buffer = queue.makeCommandBuffer()!
        let encoder = buffer.makeComputeCommandEncoder()!
        encoder.setComputePipelineState(pipeline)
        encoder.setBuffer(a, offset: 0, index: 0)
        encoder.setBuffer(c, offset: 0, index: 1)
        encoder.dispatchThreads(MTLSize(width: 1024, height: 1, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: 256, height: 1, depth: 1))
        encoder.endEncoding()
        let start = Date()
        buffer.commit()
        buffer.waitUntilCompleted()
        trips.append(Date().timeIntervalSince(start))
    }
    trips.sort()
    info["roundtrip_median_ms"] = trips[trips.count / 2] * 1000
    info["roundtrip_p90_ms"] = trips[trips.count * 9 / 10] * 1000
    let best = seconds.dropFirst().min()!
    info["kernel_ran"] = true
    info["kernel_max_abs_error"] = Double(worst)
    info["kernel_best_ms"] = best * 1000
    info["kernel_gflops"] = Double(n) * 256 * 2 / best / 1e9
} catch {
    info["kernel_ran"] = false
    info["kernel_error"] = "\(error)"
}
emit(info)
