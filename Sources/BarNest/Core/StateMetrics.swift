import CoreGraphics
import Foundation

enum StateMetric: String, CaseIterable {
    case memory, temperature, cpu, fan, disk, network

    static let bundle = "com.better365.menubar"
    var identifier: String { "\(Self.bundle).\(rawValue)" }
    var label: String {
        switch self {
        case .memory: return "内存占用"
        case .temperature: return "温度"
        case .cpu: return "CPU 占用"
        case .fan: return "风扇转速"
        case .disk: return "硬盘占用"
        case .network: return "实时网速"
        }
    }

    static func named(_ title: String) -> Self? {
        allCases.first { $0.identifier == title }
    }

    static func preferredPositions() -> [Self: CGFloat] {
        // State is sandboxed. macOS defaults resolves its container preferences.
        let reader = Process()
        reader.executableURL = URL(fileURLWithPath: "/usr/bin/defaults")
        reader.arguments = ["export", bundle, "-"]
        let output = Pipe()
        reader.standardOutput = output
        reader.standardError = FileHandle.nullDevice
        guard (try? reader.run()) != nil else { return [:] }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2) {
            if reader.isRunning { reader.terminate() }
        }
        let data = output.fileHandleForReading.readDataToEndOfFile()
        reader.waitUntilExit()
        guard reader.terminationStatus == 0,
              let defaults = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { return [:] }
        return allCases.reduce(into: [:]) { positions, metric in
            if let number = defaults["NSStatusItem Preferred Position \(metric.identifier)"] as? NSNumber {
                positions[metric] = CGFloat(number.doubleValue)
            }
        }
    }
}

struct StateWindowCatalog {
    struct Window {
        let id: CGWindowID
        let title: String
        let frame: CGRect
    }

    private var known: [CGWindowID: StateMetric] = [:]
    private var pid: Int32?

    private static func display(for frame: CGRect, among displays: [CGRect]) -> CGRect? {
        let possible = displays.filter { $0.minX <= frame.midX && frame.midX < $0.maxX }
        if possible.count == 1 { return possible.first }
        return possible.first { abs($0.minY - frame.minY) <= 2 }
    }

    mutating func resolve(_ windows: [Window], sourcePID: Int32?, displays: [CGRect], positions: @autoclosure () -> [StateMetric: CGFloat]) -> [CGWindowID: StateMetric] {
        if sourcePID != pid { known.removeAll(); pid = sourcePID }
        let live = Set(windows.map(\.id))
        known = known.filter { live.contains($0.key) }
        for window in windows {
            if let metric = StateMetric.named(window.title) { known[window.id] = metric }
        }
        // Status-item preferred positions measure the distance from the right
        // edge of the display to the right edge of the item. Use a complete,
        // unambiguous match before naming anonymous replicas on a display.
        lazy var saved = positions()
        for display in displays {
            let replicas = windows.filter { $0.title == StateMetric.bundle && Self.display(for: $0.frame, among: displays) == display }
            guard !replicas.isEmpty, replicas.contains(where: { known[$0.id] == nil }) else { continue }
            var matches: [CGWindowID: StateMetric] = [:]
            for window in replicas {
                let distance = display.maxX - window.frame.maxX
                let possible = saved.filter { abs($0.value - distance) < 1 }
                if possible.count == 1, let metric = possible.first?.key { matches[window.id] = metric }
            }
            guard matches.count == replicas.count, Set(matches.values).count == matches.count,
                  matches.allSatisfy({ known[$0.key] == nil || known[$0.key] == $0.value }) else { continue }
            known.merge(matches) { old, _ in old }
        }
        return known
    }
}
