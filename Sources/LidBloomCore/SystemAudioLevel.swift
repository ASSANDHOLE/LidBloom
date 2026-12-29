import CoreAudio
import Foundation

/// The sound this Mac is playing, as a `SoundLevelSource`.
public enum SystemSound {
    /// A source for the system's audio, or `nil` before macOS 14.2, which has no process taps.
    @MainActor
    public static func source() -> SoundLevelSource? {
        if #available(macOS 14.2, *) { return SystemAudioLevel() }
        return nil
    }
}

/// Meters system output in memory. Auto mode watches playback state without an
/// audio tap while idle. Always mode holds a tap while Sound is running.
///
/// The tap needs the user's permission, "System Audio Recording Only" (System Settings › Privacy &
/// Security › Screen & System Audio Recording), which macOS asks for the first time; the app's
/// `NSAudioCaptureUsageDescription` gives the reason. The tap is read through a private aggregate
/// device made of it and the default output device, as Apple's sample code does, and set up again when
/// the default output device changes (headphones plugged in, say).
@available(macOS 14.2, *)
@MainActor
public final class SystemAudioLevel: SoundLevelSource {
    private let meter = SharedMeter()
    private let queue = DispatchQueue(label: "com.assandhole.lidbloom.sound", qos: .userInteractive)
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var isListening = false
    private var mode = ListeningMode.automatic
    private var gate = CaptureGate()
    private let playback = PlaybackMonitor()
    private var retryRequested = false
    private var routeChanged = false
    private var route: String?

    public init() {
        playback.onOutputStopped = { [weak self] id in self?.gate.outputStopped(id) }
    }

    public var loudness: Double { meter.loudness }
    public var hasAudio: Bool { meter.hasAudio }
    public var capturePaused: Bool { isListening && tap == kAudioObjectUnknown }
    public func configure(_ settings: MusicSettings) {
        meter.configure(settings)
        guard mode != settings.listening else { return }
        mode = settings.listening
        if isListening {
            if mode == .automatic { playback.start() } else { playback.stop() }
        }
    }
    public func retryCapture() {
        if capturePaused { retryRequested = true }
    }

    public func start() throws {
        guard !isListening else { return }
        isListening = true
        if mode == .automatic { playback.start() }
        route = Self.defaultOutputUID()
        observeDefaultOutputDevice()
        try updateCapture()
    }

    public func updateCapture() throws {
        guard isListening else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let outputs = mode == .automatic ? playback.outputs(at: now) : []
        let action = gate.update(at: now, mode: mode, outputs: outputs, audible: meter.hasAudio,
                                 retry: retryRequested, deviceChanged: routeChanged)
        retryRequested = false
        routeChanged = false
        guard action != .none else { return }
        if action == .close || action == .reconnect { close() }
        // Let the last measured level fade without keeping the tap open.
        // Start each new capture with a fresh meter.
        guard action != .close else { return }
        meter.reset()
        do {
            try open()
            gate.didOpen(at: ProcessInfo.processInfo.systemUptime)
        } catch {
            stop()
            throw error
        }
    }

    public func stop() {
        isListening = false
        playback.stop()
        gate = CaptureGate()
        retryRequested = false
        routeChanged = false
        route = nil
        if let outputListener {
            var address = Self.defaultOutputAddress
            AudioObjectRemovePropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, outputListener)
            self.outputListener = nil
        }
        close()
        meter.reset()
    }

    // MARK: - The tap

    private func open() throws {
        let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
        description.uuid = UUID()
        description.name = "Lid Bloom"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        var tapID = AudioObjectID(kAudioObjectUnknown)
        var status = AudioHardwareCreateProcessTap(description, &tapID)
        guard status == noErr, tapID != kAudioObjectUnknown else { throw SoundError.cannotListen(status: status) }
        tap = tapID

        var format = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var address = AudioObjectPropertyAddress(mSelector: kAudioTapPropertyFormat,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        status = AudioObjectGetPropertyData(tapID, &address, 0, nil, &size, &format)
        guard status == noErr else { throw SoundError.cannotListen(status: status) }
        guard format.mFormatID == kAudioFormatLinearPCM, format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32, format.mSampleRate > 0
        else { throw SoundError.cannotListen(status: kAudioHardwareUnsupportedOperationError) }
        let sampleRate = format.mSampleRate

        var aggregateDescription: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Lid Bloom Sound",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: description.uuid.uuidString]],
        ]
        if let outputUID = Self.defaultOutputUID() {
            aggregateDescription[kAudioAggregateDeviceMainSubDeviceKey] = outputUID
            aggregateDescription[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputUID]]
        }
        var aggregateID = AudioObjectID(kAudioObjectUnknown)
        status = AudioHardwareCreateAggregateDevice(aggregateDescription as CFDictionary, &aggregateID)
        guard status == noErr, aggregateID != kAudioObjectUnknown else { throw SoundError.cannotListen(status: status) }
        aggregate = aggregateID

        let meter = self.meter
        let filters = StereoAnalysis(rate: sampleRate)
        var procID: AudioDeviceIOProcID?
        // Runs on the audio queue, so it mustn't inherit this method's main-actor isolation.
        status = AudioDeviceCreateIOProcIDWithBlock(&procID, aggregateID, queue) { @Sendable _, input, _, _, _ in
            filters.feed(input, to: meter)
        }
        guard status == noErr, let procID else { throw SoundError.cannotListen(status: status) }
        self.procID = procID
        status = AudioDeviceStart(aggregateID, procID)
        guard status == noErr else { throw SoundError.cannotListen(status: status) }
    }

    private func close() {
        if let procID {
            AudioDeviceStop(aggregate, procID)
            AudioDeviceDestroyIOProcID(aggregate, procID)
            self.procID = nil
        }
        if aggregate != kAudioObjectUnknown {
            AudioHardwareDestroyAggregateDevice(aggregate)
            aggregate = AudioObjectID(kAudioObjectUnknown)
        }
        if tap != kAudioObjectUnknown {
            AudioHardwareDestroyProcessTap(tap)
            tap = AudioObjectID(kAudioObjectUnknown)
        }
    }

    // MARK: - The output device

    private static var defaultOutputAddress: AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                   mScope: kAudioObjectPropertyScopeGlobal,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    /// The default output device's UID, or `nil` if there's none (then the aggregate is the tap alone).
    private static func defaultOutputUID() -> String? {
        var address = defaultOutputAddress
        var deviceID = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID) == noErr,
              deviceID != kAudioObjectUnknown
        else { return nil }
        address = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID,
                                             mScope: kAudioObjectPropertyScopeGlobal,
                                             mElement: kAudioObjectPropertyElementMain)
        var uid: Unmanaged<CFString>?
        size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &uid) == noErr, let uid else { return nil }
        return uid.takeRetainedValue() as String
    }

    /// Sets the tap up again when the default output device changes: the aggregate device was built
    /// around the old one.
    private func observeDefaultOutputDevice() {
        var address = Self.defaultOutputAddress
        let listener: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            MainActor.assumeIsolated {
                guard let self, self.isListening else { return }
                let next = Self.defaultOutputUID()
                guard self.route != next else { return }
                self.route = next
                self.routeChanged = true
            }
        }
        guard AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &address, .main, listener) == noErr
        else { return }
        outputListener = listener
    }
}

/// Only the serial Core Audio queue touches filter memory. Two preallocated
/// channels handle both interleaved stereo and separate left/right buffers.
private final class StereoAnalysis: @unchecked Sendable {
    private var filters: [BandMeter]
    private let rate: Double

    init(rate: Double) {
        self.rate = rate
        filters = Array(repeating: BandMeter(sampleRate: rate), count: 2)
    }

    func feed(_ list: UnsafePointer<AudioBufferList>, to meter: SharedMeter) {
        let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: list))
        var energy = MusicEnergy()
        var offset = 0
        for buffer in buffers {
            guard let data = buffer.mData, offset < 2 else { continue }
            let channels = max(1, Int(buffer.mNumberChannels))
            let frames = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size / channels
            let samples = data.assumingMemoryBound(to: Float.self)
            for channel in 0..<min(channels, 2 - offset) {
                var filter = filters[offset]
                for i in 0..<frames {
                    filter.add(Double(samples[i * channels + channel]), to: &energy)
                }
                filters[offset] = filter
                offset += 1
            }
        }
        if offset > 0 { meter.feed(energy, seconds: Double(energy.samples / offset) / rate) }
    }
}

private final class SharedMeter: @unchecked Sendable {
    private let lock = NSLock()
    private var response = MusicResponse()
    private var settings = MusicSettings()
    private var lastBuffer = 0.0
    private var lastAudible = -Double.infinity

    var hasAudio: Bool {
        // Latch short sounds across lighting ticks. A stopped output may deliver
        // no further buffers, so time out even without a stream of zero samples.
        lock.withLock { ProcessInfo.processInfo.systemUptime - lastAudible < 0.08 }
    }

    var loudness: Double {
        lock.withLock {
            // Some devices stop delivering callbacks when the last player stops.
            let gap = ProcessInfo.processInfo.systemUptime - lastBuffer
            return gap < 0.1 ? response.loudness : response.loudness * exp(-3 * (gap - 0.1) / settings.fadeOut)
        }
    }

    func reset() {
        lock.withLock {
            response = MusicResponse()
            lastBuffer = 0
            lastAudible = -.infinity
        }
    }
    func configure(_ value: MusicSettings) { lock.withLock { settings = value } }
    func feed(_ energy: MusicEnergy, seconds: Double) {
        lock.withLock {
            response.add(energy, seconds: seconds, settings: settings)
            lastBuffer = ProcessInfo.processInfo.systemUptime
            if energy.audible { lastAudible = lastBuffer }
        }
    }
}
