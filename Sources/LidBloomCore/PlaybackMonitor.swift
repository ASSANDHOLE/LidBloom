import CoreAudio
import Foundation

/// Tracks output *streams*, never their samples. Once an open stream has proved
/// silent, ignore it until a new start event. Reopening a tap on a timer would
/// keep re-triggering the system audio privacy indicator.
public struct CaptureGate: Sendable {
    public enum Action: Equatable, Sendable { case none, open, close, reconnect }
    public static let silenceTimeout = 5.0
    private var continuing: Set<AudioObjectID> = []
    private var lastActivity: Double?
    private var waitingForOutput = false

    public init() {}

    /// Invalidate the old stream as soon as a stop is observed. If the same
    /// process restarts before the next lighting tick, it counts as a new
    /// start. A stream that also stops before that tick cannot open the tap.
    public mutating func outputStopped(_ id: AudioObjectID) {
        continuing.remove(id)
    }

    /// Opening a tap can block on the first consent dialog. Give playback a
    /// full grace period after the device is ready, regardless of that delay.
    mutating func didOpen(at time: Double) {
        lastActivity = time
    }

    public mutating func update(at time: Double, mode: ListeningMode, outputs: Set<AudioObjectID>, audible: Bool,
                                retry: Bool = false, deviceChanged: Bool = false) -> Action {
        let started = !outputs.isSubset(of: continuing)
        continuing = outputs
        guard let lastActivity else {
            guard mode == .always || started || retry || (deviceChanged && !outputs.isEmpty) else { return .none }
            // Manual resume must still work if Core Audio reports no output.
            waitingForOutput = mode == .automatic && retry && outputs.isEmpty
            self.lastActivity = time
            return .open
        }

        if !outputs.isEmpty || audible || mode == .always { waitingForOutput = false }
        if deviceChanged {
            if mode == .automatic && outputs.isEmpty {
                self.lastActivity = nil
                return .close
            }
            self.lastActivity = time
            return .reconnect
        }
        // A new output can be reported before its first audio buffer. Give it
        // a fresh grace period even when the old stream just timed out. A
        // continuing silent output does not keep extending the deadline.
        if audible || (mode == .automatic && started) {
            self.lastActivity = time
            return .none
        }
        guard mode == .automatic else { return .none }
        let stopped = outputs.isEmpty && !waitingForOutput
        if stopped || time - lastActivity >= Self.silenceTimeout {
            self.lastActivity = nil
            return .close
        }
        return .none
    }
}

/// Core Audio's process list and output-running flags need no recording tap.
/// No app names, tracks, or content are collected. The aggregate device that
/// Lid Bloom opens itself must never serve as a reason to start recording.
@available(macOS 14.2, *)
@MainActor
final class PlaybackMonitor {
    var onOutputStopped: ((AudioObjectID) -> Void)?
    private static let system = AudioObjectID(kAudioObjectSystemObject)
    private var listListener: AudioObjectPropertyListenerBlock?
    private var listeners: [AudioObjectID: AudioObjectPropertyListenerBlock] = [:]
    private var running: Set<AudioObjectID> = []
    private var nextScan = 0.0
    private var observing = false

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    private static func word(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var key = address(selector)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        guard AudioObjectGetPropertyData(object, &key, 0, nil, &size, &value) == noErr else { return nil }
        return value
    }

    private static func processes() -> Set<AudioObjectID>? {
        var key = address(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &key, 0, nil, &size) == noErr else { return nil }
        let stride = MemoryLayout<AudioObjectID>.stride
        guard size > 0 else { return [] }
        guard Int(size).isMultiple(of: stride) else { return nil }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / stride)
        let status = ids.withUnsafeMutableBytes {
            AudioObjectGetPropertyData(system, &key, 0, nil, &size, $0.baseAddress!)
        }
        guard status == noErr else { return nil }
        return Set(ids.prefix(Int(size) / stride).filter { id in
            guard let pid = word(id, kAudioProcessPropertyPID) else { return false }
            return pid != UInt32(getpid())
        })
    }

    func start() {
        guard !observing else { return }
        observing = true
        var key = Self.address(kAudioHardwarePropertyProcessObjectList)
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated { self?.rescan() }
        }
        if AudioObjectAddPropertyListenerBlock(Self.system, &key, .main, listener) == noErr {
            listListener = listener
        }
        rescan()
    }

    func stop() {
        observing = false
        if let listListener {
            var key = Self.address(kAudioHardwarePropertyProcessObjectList)
            AudioObjectRemovePropertyListenerBlock(Self.system, &key, .main, listListener)
            self.listListener = nil
        }
        for id in Array(listeners.keys) { remove(id) }
        running.removeAll()
    }

    func outputs(at time: Double) -> Set<AudioObjectID> {
        // Reconcile stale/missed notifications. This only reads stream state,
        // even when an app leaves the same silent stream running all day.
        if time >= nextScan { rescan() }
        return running
    }

    private func rescan() {
        guard observing else { return }
        let now = ProcessInfo.processInfo.systemUptime
        nextScan = now + 1
        guard let ids = Self.processes() else { return }
        for id in Set(listeners.keys).subtracting(ids) { remove(id) }
        for id in running.subtracting(ids) { stopOutput(id) }
        for id in ids {
            if listeners[id] == nil {
                // Some HAL clients only announce 'pir?' (process I/O), even
                // when 'piro' (output) changes. Confirm actual output on every
                // process notification, including for clients with input open.
                let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                    MainActor.assumeIsolated {
                        guard let self, self.listeners[id] != nil else { return }
                        self.read(id)
                    }
                }
                var key = Self.address(kAudioObjectPropertySelectorWildcard)
                if AudioObjectAddPropertyListenerBlock(id, &key, .main, listener) == noErr {
                    listeners[id] = listener
                }
            }
            read(id)
        }
        if listListener != nil && listeners.count == ids.count { nextScan = now + 5 }
    }

    private func read(_ id: AudioObjectID) {
        guard observing, let output = Self.word(id, kAudioProcessPropertyIsRunningOutput) else { return }
        if output != 0 { running.insert(id) } else { stopOutput(id) }
    }

    private func stopOutput(_ id: AudioObjectID) {
        if running.remove(id) != nil { onOutputStopped?(id) }
    }

    private func remove(_ id: AudioObjectID) {
        guard let listener = listeners.removeValue(forKey: id) else { return }
        var key = Self.address(kAudioObjectPropertySelectorWildcard)
        AudioObjectRemovePropertyListenerBlock(id, &key, .main, listener)
    }
}
