import Foundation
import IOKit
import Observation

struct StatsSample: Equatable {
    var cpu = 0.0, user = 0.0, system = 0.0
    var cores: [Double] = []
    var memoryUsed: UInt64 = 0
    var memoryTotal: UInt64 = ProcessInfo.processInfo.physicalMemory
    var pressure = "Normal"
    var down = 0.0, up = 0.0
    var gpu: Double?
    var gpuPeak = 0.0
    var diskFree: Int64 = 0
    var diskTotal: Int64 = 0
}

/// Sampled once a second, only while the Stats tab is visible.
@Observable
final class StatsService {
    var sample = StatsSample()
    var cpuHistory: [Double] = []
    var memoryHistory: [Double] = []
    var networkHistory: [Double] = []
    var gpuHistory: [Double] = []

    @ObservationIgnored private var ticker: Ticker?
    @ObservationIgnored private var lastTicks: [[UInt32]] = []
    @ObservationIgnored private var lastNetwork: (rx: UInt64, tx: UInt64, time: Date)?
    @ObservationIgnored private var diskCountdown = 0
    @ObservationIgnored private let host = mach_host_self()

    var running: Bool { ticker != nil }

    func setVisible(_ visible: Bool) {
        if visible, ticker == nil {
            lastTicks = []
            lastNetwork = nil
            diskCountdown = 0
            read()
            ticker = Ticker(every: 1, leeway: 0.1) { [weak self] in self?.read() }
        } else if !visible, ticker != nil {
            ticker = nil
            cpuHistory = []; memoryHistory = []; networkHistory = []; gpuHistory = []
            sample = StatsSample()
        }
    }

    private static func push(_ history: inout [Double], _ value: Double) {
        history.append(value)
        if history.count > 30 { history.removeFirst(history.count - 30) }
    }

    private func read() {
        var next = sample
        readCPU(&next)
        readMemory(&next)
        readNetwork(&next)
        next.gpu = Self.gpuUtilization()
        if let g = next.gpu { next.gpuPeak = max(next.gpuPeak, g) }
        if diskCountdown == 0 {
            let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeTotalCapacityKey])
            next.diskFree = values?.volumeAvailableCapacityForImportantUsage ?? 0
            next.diskTotal = Int64(values?.volumeTotalCapacity ?? 0)
            diskCountdown = 15
        }
        diskCountdown -= 1
        sample = next
        Self.push(&cpuHistory, next.cpu)
        Self.push(&memoryHistory, Double(next.memoryUsed) / Double(next.memoryTotal))
        Self.push(&networkHistory, next.down + next.up)
        Self.push(&gpuHistory, next.gpu ?? 0)
    }

    private func readCPU(_ sample: inout StatsSample) {
        var count: natural_t = 0
        var info: processor_info_array_t?
        var infoCount: mach_msg_type_number_t = 0
        guard host_processor_info(host, PROCESSOR_CPU_LOAD_INFO, &count, &info, &infoCount) == KERN_SUCCESS, let info else { return }
        defer { vm_deallocate(mach_task_self_, vm_address_t(bitPattern: info), vm_size_t(infoCount) * vm_size_t(MemoryLayout<integer_t>.stride)) }
        let ticks: [[UInt32]] = (0..<Int(count)).map { core in
            (0..<Int(CPU_STATE_MAX)).map { UInt32(bitPattern: info[core * Int(CPU_STATE_MAX) + $0]) }
        }
        defer { lastTicks = ticks }
        guard lastTicks.count == ticks.count else { sample.cores = Array(repeating: 0, count: ticks.count); return }
        var user = 0.0, system = 0.0, total = 0.0
        sample.cores = zip(ticks, lastTicks).map { now, before in
            let d = zip(now, before).map { Double($0 &- $1) }
            let u = d[Int(CPU_STATE_USER)] + d[Int(CPU_STATE_NICE)], s = d[Int(CPU_STATE_SYSTEM)]
            let all = u + s + d[Int(CPU_STATE_IDLE)]
            user += u; system += s; total += all
            return all > 0 ? (u + s) / all : 0
        }
        if total > 0 {
            sample.user = user / total
            sample.system = system / total
            sample.cpu = sample.user + sample.system
        }
    }

    private func readMemory(_ sample: inout StatsSample) {
        var stats = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let ok = withUnsafeMutablePointer(to: &stats) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { host_statistics64(host, HOST_VM_INFO64, $0, &count) }
        }
        guard ok == KERN_SUCCESS else { return }
        let page = UInt64(getpagesize())
        let app = UInt64(stats.internal_page_count) &- min(UInt64(stats.purgeable_count), UInt64(stats.internal_page_count))
        sample.memoryUsed = (app + UInt64(stats.wire_count) + UInt64(stats.compressor_page_count)) * page
        var level: Int32 = 1
        var size = MemoryLayout<Int32>.size
        sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0)
        sample.pressure = level >= 4 ? "Critical" : level >= 2 ? "High" : "Normal"
    }

    private func readNetwork(_ sample: inout StatsSample) {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return }
        defer { freeifaddrs(list) }
        var rx: UInt64 = 0, tx: UInt64 = 0
        var cursor = list
        while let entry = cursor {
            defer { cursor = entry.pointee.ifa_next }
            guard entry.pointee.ifa_addr?.pointee.sa_family == UInt8(AF_LINK), let data = entry.pointee.ifa_data else { continue }
            let name = String(cString: entry.pointee.ifa_name)
            guard name.hasPrefix("en") || name.hasPrefix("pdp_ip") else { continue }
            let counters = data.assumingMemoryBound(to: if_data.self).pointee
            rx += UInt64(counters.ifi_ibytes)
            tx += UInt64(counters.ifi_obytes)
        }
        let now = Date()
        if let last = lastNetwork {
            let seconds = max(0.1, now.timeIntervalSince(last.time))
            // The kernel counters are 32 bit and may wrap.
            sample.down = rx >= last.rx ? Double(rx - last.rx) / seconds : 0
            sample.up = tx >= last.tx ? Double(tx - last.tx) / seconds : 0
        }
        lastNetwork = (rx, tx, now)
    }

    private static func gpuUtilization() -> Double? {
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOAccelerator"), &iterator) == KERN_SUCCESS else { return nil }
        defer { IOObjectRelease(iterator) }
        var result: Double?
        while case let service = IOIteratorNext(iterator), service != 0 {
            if result == nil,
               let stats = IORegistryEntryCreateCFProperty(service, "PerformanceStatistics" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() as? [String: Any],
               let used = (stats["Device Utilization %"] as? NSNumber)?.doubleValue {
                result = used / 100
            }
            IOObjectRelease(service)
        }
        return result
    }

    func demo() {
        sample = StatsSample(cpu: 0.20, user: 0.13, system: 0.07, cores: [0.5, 0.75, 0.35, 0.6, 0.25, 0.3, 0.2, 0.45],
                             memoryUsed: 12_240_000_000, memoryTotal: 17_179_869_184, pressure: "Normal",
                             down: 1_900_000, up: 80_000, gpu: 0.25, gpuPeak: 0.31, diskFree: 213_000_000_000, diskTotal: 494_000_000_000)
        cpuHistory = [0.16, 0.2, 0.15, 0.23, 0.18, 0.27, 0.2, 0.17, 0.25, 0.2, 0.18]
        memoryHistory = [0.66, 0.67, 0.66, 0.68, 0.69, 0.68, 0.7, 0.71, 0.72, 0.71, 0.72]
        networkHistory = [1, 1.3, 1.2, 4, 2, 6, 3, 1.5, 4.5, 2, 1.4].map { $0 * 300_000 }
        gpuHistory = [0.2, 0.23, 0.21, 0.28, 0.25, 0.23, 0.29, 0.25, 0.22, 0.24, 0.25]
    }
}
