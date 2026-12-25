import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import SwiftUI

// MARK: - Ring Buffer

final class RingBuffer {
    private let capacity: Int
    private var buffer: [Float]
    private var readIndex: Int = 0
    private var writeIndex: Int = 0
    private let lock = NSLock()

    init(capacity: Int = 16384) {
        self.capacity = capacity
        self.buffer = [Float](repeating: 0, count: capacity)
    }

    func reset() {
        lock.lock()
        readIndex = 0
        writeIndex = 0
        lock.unlock()
    }

    func writeBatch(_ samples: UnsafePointer<Float>, count: Int) {
        lock.lock()
        for i in 0..<count {
            let next = (writeIndex + 1) % capacity
            if next == readIndex {
                readIndex = (readIndex + 1) % capacity
            }
            buffer[writeIndex] = samples[i]
            writeIndex = next
        }
        lock.unlock()
    }

    func readBatch(into out: UnsafeMutablePointer<Float>, count: Int, outRight: UnsafeMutablePointer<Float>? = nil) {
        lock.lock()
        let available = (writeIndex - readIndex + capacity) % capacity
        if available > 4096 {
            readIndex = (writeIndex - 1024 + capacity) % capacity
        }
        for i in 0..<count {
            if readIndex == writeIndex {
                out[i] = 0
                outRight?[i] = 0
            } else {
                let s = buffer[readIndex]
                readIndex = (readIndex + 1) % capacity
                out[i] = s
                outRight?[i] = s
            }
        }
        lock.unlock()
    }
}

// MARK: - RBJ Biquad Filter

struct Biquad {
    private var b0: Float = 1
    private var b1: Float = 0
    private var b2: Float = 0
    private var a1: Float = 0
    private var a2: Float = 0
    private var x1: Float = 0
    private var x2: Float = 0
    private var y1: Float = 0
    private var y2: Float = 0

    @inline(__always)
    mutating func process(_ x: Float) -> Float {
        let y = b0 * x + b1 * x1 + b2 * x2 - a1 * y1 - a2 * y2
        x2 = x1
        x1 = x
        y2 = y1
        y1 = y
        return y
    }

    static func highPass(freq: Float, sampleRate: Float, q: Float = 0.7071) -> Biquad {
        let w0 = 2.0 * Float.pi * freq / sampleRate
        let cosW = cosf(w0)
        let alpha = sinf(w0) / (2.0 * q)
        let a0 = 1.0 + alpha
        var f = Biquad()
        f.b0 = ((1.0 + cosW) * 0.5) / a0
        f.b1 = (-(1.0 + cosW)) / a0
        f.b2 = ((1.0 + cosW) * 0.5) / a0
        f.a1 = (-2.0 * cosW) / a0
        f.a2 = (1.0 - alpha) / a0
        return f
    }

    static func peaking(freq: Float, sampleRate: Float, gainDb: Float, q: Float) -> Biquad {
        let a = powf(10.0, gainDb / 40.0)
        let w0 = 2.0 * Float.pi * freq / sampleRate
        let cosW = cosf(w0)
        let alpha = sinf(w0) / (2.0 * q)
        let a0 = 1.0 + alpha / a
        var f = Biquad()
        f.b0 = (1.0 + alpha * a) / a0
        f.b1 = (-2.0 * cosW) / a0
        f.b2 = (1.0 - alpha * a) / a0
        f.a1 = (-2.0 * cosW) / a0
        f.a2 = (1.0 - alpha / a) / a0
        return f
    }

    static func highShelf(freq: Float, sampleRate: Float, gainDb: Float, slope: Float = 0.7071) -> Biquad {
        let a = powf(10.0, gainDb / 40.0)
        let w0 = 2.0 * Float.pi * freq / sampleRate
        let cosW = cosf(w0)
        let sinW = sinf(w0)
        let alpha = (sinW * 0.5) * sqrtf((a + 1.0 / a) * (1.0 / slope - 1.0) + 2.0)
        let sqrtA2Alpha = 2.0 * sqrtf(a) * alpha
        let a0 = (a + 1.0) - (a - 1.0) * cosW + sqrtA2Alpha
        var f = Biquad()
        f.b0 = (a * ((a + 1.0) + (a - 1.0) * cosW + sqrtA2Alpha)) / a0
        f.b1 = (-2.0 * a * ((a - 1.0) + (a + 1.0) * cosW)) / a0
        f.b2 = (a * ((a + 1.0) + (a - 1.0) * cosW - sqrtA2Alpha)) / a0
        f.a1 = (2.0 * ((a - 1.0) - (a + 1.0) * cosW)) / a0
        f.a2 = ((a + 1.0) - (a - 1.0) * cosW - sqrtA2Alpha) / a0
        return f
    }
}

// MARK: - CoreAudio Helpers

struct AudioInputDevice: Identifiable, Equatable {
    let id: AudioDeviceID
    let name: String
    let channels: Int
    let isBuiltIn: Bool
}

func getAllDeviceIDs() -> [AudioDeviceID] {
    var propSize: UInt32 = 0
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &propSize) == noErr else {
        return []
    }
    let count = Int(propSize) / MemoryLayout<AudioDeviceID>.size
    var ids = [AudioDeviceID](repeating: 0, count: count)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &propSize, &ids) == noErr else {
        return []
    }
    return ids
}

func getDeviceName(_ id: AudioDeviceID) -> String {
    var name: Unmanaged<CFString>?
    var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioObjectPropertyName,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    if AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &name) == noErr,
       let n = name?.takeUnretainedValue() as String? {
        return n
    }
    return "Device \(id)"
}

func getInputChannelCount(_ id: AudioDeviceID) -> Int {
    var propSize: UInt32 = 0
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyStreamConfiguration,
        mScope: kAudioDevicePropertyScopeInput,
        mElement: kAudioObjectPropertyElementMain
    )
    guard AudioObjectGetPropertyDataSize(id, &addr, 0, nil, &propSize) == noErr, propSize > 0 else {
        return 0
    }
    let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(propSize), alignment: MemoryLayout<AudioBufferList>.alignment)
    defer { raw.deallocate() }
    let abl = raw.assumingMemoryBound(to: AudioBufferList.self)
    guard AudioObjectGetPropertyData(id, &addr, 0, nil, &propSize, abl) == noErr else {
        return 0
    }
    let buffers = UnsafeMutableAudioBufferListPointer(abl)
    return buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
}

func getTransportType(_ id: AudioDeviceID) -> UInt32 {
    var transport: UInt32 = 0
    var size = UInt32(MemoryLayout<UInt32>.size)
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyTransportType,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &transport)
    return transport
}

func listInputDevices() -> [AudioInputDevice] {
    getAllDeviceIDs().compactMap { id in
        let ch = getInputChannelCount(id)
        guard ch > 0 else { return nil }
        let name = getDeviceName(id)
        // Exclude BlackHole to prevent audio feedback loops
        if name.localizedCaseInsensitiveContains("BlackHole") { return nil }
        let transport = getTransportType(id)
        let builtIn = (transport == kAudioDeviceTransportTypeBuiltIn)
        return AudioInputDevice(id: id, name: name, channels: ch, isBuiltIn: builtIn)
    }
}

func findDeviceID(nameContains substring: String) -> AudioDeviceID? {
    getAllDeviceIDs().first { getDeviceName($0).localizedCaseInsensitiveContains(substring) }
}

func deviceExists(_ target: AudioDeviceID) -> Bool {
    getAllDeviceIDs().contains(target)
}

func getDefaultInputDevice() -> AudioDeviceID? {
    var id = AudioDeviceID(0)
    var size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &id) == noErr else {
        return nil
    }
    return id
}

func setDefaultInputDevice(_ id: AudioDeviceID) -> Bool {
    var dev = id
    let size = UInt32(MemoryLayout<AudioDeviceID>.size)
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDefaultInputDevice,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    return AudioObjectSetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, size, &dev) == noErr
}

func getNominalSampleRate(_ id: AudioDeviceID) -> Float64 {
    var rate: Float64 = 48000
    var size = UInt32(MemoryLayout<Float64>.size)
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioDevicePropertyNominalSampleRate,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &rate)
    return rate
}

func logMsg(_ msg: String) {
    let ts = ISO8601DateFormatter().string(from: Date())
    fputs("[\(ts)] MicBoost: \(msg)\n", stderr)
    fflush(stderr)
}

// MARK: - Audio Bridge

final class AudioBridge {
    let ring = RingBuffer(capacity: 16384)
    private let paramLock = NSLock()
    private var _targetLinearGain: Float
    private var _smoothedLinearGain: Float
    private var _eqEnabled: Bool
    private var _compressorEnabled: Bool
    private var _peakOut: Float = 0

    // Dynamic-mic Broadcast EQ chain (tuned for RØDE PodMic & similar dynamic mics)
    private var hpf: Biquad
    private var mudCut: Biquad
    private var boxCut: Biquad
    private var airShelf: Biquad

    // Gentle 3:1 Broadcast Compressor
    private var compEnv: Float = 0
    private let compAttackCoeff: Float
    private let compReleaseCoeff: Float
    private let compThresholdDb: Float = -18.0
    private let compRatio: Float = 3.0
    private let compKneeDb: Float = 6.0

    var scratch: [Float] = [Float](repeating: 0, count: 8192)
    var inputUnit: AudioUnit?
    var outputUnit: AudioUnit?
    let inputID: AudioDeviceID
    let outputID: AudioDeviceID
    let inputChannels: Int
    let sampleRate: Float64

    init(
        inputID: AudioDeviceID,
        outputID: AudioDeviceID,
        inputChannels: Int,
        gainDb: Float,
        eqEnabled: Bool,
        compressorEnabled: Bool,
        sampleRate: Float64
    ) {
        self.inputID = inputID
        self.outputID = outputID
        self.inputChannels = max(1, min(2, inputChannels))
        self.sampleRate = sampleRate
        let lin = powf(10.0, gainDb / 20.0)
        self._targetLinearGain = lin
        self._smoothedLinearGain = lin
        self._eqEnabled = eqEnabled
        self._compressorEnabled = compressorEnabled

        let sr = Float(sampleRate)
        self.hpf = Biquad.highPass(freq: 80.0, sampleRate: sr)
        self.mudCut = Biquad.peaking(freq: 160.0, sampleRate: sr, gainDb: -3.0, q: 1.2)
        self.boxCut = Biquad.peaking(freq: 450.0, sampleRate: sr, gainDb: -1.8, q: 1.4)
        self.airShelf = Biquad.highShelf(freq: 9000.0, sampleRate: sr, gainDb: 1.5)

        self.compAttackCoeff = expf(-1.0 / (0.010 * sr))
        self.compReleaseCoeff = expf(-1.0 / (0.150 * sr))
    }

    func setGainDb(_ db: Float) {
        paramLock.lock()
        _targetLinearGain = powf(10.0, db / 20.0)
        paramLock.unlock()
    }

    func setEqEnabled(_ enabled: Bool) {
        paramLock.lock()
        _eqEnabled = enabled
        paramLock.unlock()
    }

    func setCompressorEnabled(_ enabled: Bool) {
        paramLock.lock()
        _compressorEnabled = enabled
        paramLock.unlock()
    }

    func consumePeakOut() -> Float {
        paramLock.lock()
        let p = _peakOut
        _peakOut = 0
        paramLock.unlock()
        return p
    }

    @inline(__always)
    func processBuffer(_ ptr: UnsafeMutablePointer<Float>, count: Int) {
        paramLock.lock()
        let targetGain = _targetLinearGain
        let eqOn = _eqEnabled
        let compOn = _compressorEnabled
        paramLock.unlock()

        var g = _smoothedLinearGain
        var localPeak: Float = 0
        let coeff: Float = 0.002

        for i in 0..<count {
            g += (targetGain - g) * coeff
            var y = ptr[i] * g

            if eqOn {
                y = hpf.process(y)
                y = mudCut.process(y)
                y = boxCut.process(y)
                y = airShelf.process(y)
            }

            if compOn {
                let level = abs(y)
                let envCoeff = level > compEnv ? compAttackCoeff : compReleaseCoeff
                compEnv = envCoeff * compEnv + (1.0 - envCoeff) * level
                if compEnv > 0.0001 {
                    let levelDb = 20.0 * log10f(compEnv)
                    let halfKnee = compKneeDb * 0.5
                    let overshoot = levelDb - compThresholdDb
                    var gainReductionDb: Float = 0
                    if overshoot > halfKnee {
                        gainReductionDb = overshoot * (1.0 - 1.0 / compRatio)
                    } else if overshoot > -halfKnee {
                        let t = overshoot + halfKnee
                        gainReductionDb = ((1.0 - 1.0 / compRatio) * t * t) / (2.0 * compKneeDb)
                    }
                    if gainReductionDb > 0 {
                        y *= powf(10.0, -gainReductionDb / 20.0)
                    }
                }
            }

            // Soft limiter starting at -3.1 dBFS, ceiling near -0.4 dBFS
            let knee: Float = 0.70
            let ceiling: Float = 0.25
            let ay = abs(y)
            if ay > knee {
                let limited = knee + ceiling * tanhf((ay - knee) / ceiling)
                y = y >= 0 ? limited : -limited
            }

            let absY = abs(y)
            if absY > localPeak { localPeak = absY }
            ptr[i] = y
        }

        _smoothedLinearGain = g
        if localPeak > 0 {
            paramLock.lock()
            if localPeak > _peakOut { _peakOut = localPeak }
            paramLock.unlock()
        }
    }

    func start() -> Bool {
        var halDesc = AudioComponentDescription(
            componentType: kAudioUnitType_Output,
            componentSubType: kAudioUnitSubType_HALOutput,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        guard let halComp = AudioComponentFindNext(nil, &halDesc) else {
            logMsg("ERROR: Failed to find HALOutput AudioUnit.")
            return false
        }

        let ctxPtr = Unmanaged.passUnretained(self).toOpaque()

        var inAUOpt: AudioUnit?
        guard AudioComponentInstanceNew(halComp, &inAUOpt) == noErr, let inAU = inAUOpt else {
            logMsg("ERROR: Failed to create input AudioUnit.")
            return false
        }
        var enableIO: UInt32 = 1
        var disableIO: UInt32 = 0
        AudioUnitSetProperty(inAU, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &enableIO, UInt32(MemoryLayout<UInt32>.size))
        AudioUnitSetProperty(inAU, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &disableIO, UInt32(MemoryLayout<UInt32>.size))
        var inDev = inputID
        AudioUnitSetProperty(inAU, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &inDev, UInt32(MemoryLayout<AudioDeviceID>.size))

        var inASBD = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: UInt32(inputChannels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
        AudioUnitSetProperty(inAU, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &inASBD, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))

        var inCB = AURenderCallbackStruct(inputProc: { (inRefCon, ioActionFlags, inTimeStamp, inBusNumber, inNumberFrames, _) -> OSStatus in
            let b = Unmanaged<AudioBridge>.fromOpaque(inRefCon).takeUnretainedValue()
            guard let au = b.inputUnit else { return noErr }
            let frames = Int(inNumberFrames)
            let chCount = b.inputChannels
            if b.scratch.count < frames * chCount {
                b.scratch = [Float](repeating: 0, count: frames * chCount)
            }
            return b.scratch.withUnsafeMutableBufferPointer { buf in
                let ch0Ptr = buf.baseAddress!
                let ablSize = MemoryLayout<AudioBufferList>.size + max(0, chCount - 1) * MemoryLayout<AudioBuffer>.size
                let ablRaw = UnsafeMutableRawPointer.allocate(byteCount: ablSize, alignment: MemoryLayout<AudioBufferList>.alignment)
                defer { ablRaw.deallocate() }
                let ablPtr = ablRaw.assumingMemoryBound(to: AudioBufferList.self)
                ablPtr.pointee.mNumberBuffers = UInt32(chCount)
                let buffers = UnsafeMutableAudioBufferListPointer(ablPtr)
                for c in 0..<chCount {
                    buffers[c] = AudioBuffer(
                        mNumberChannels: 1,
                        mDataByteSize: UInt32(frames * 4),
                        mData: buf.baseAddress!.advanced(by: c * frames)
                    )
                }

                let err = AudioUnitRender(au, ioActionFlags, inTimeStamp, inBusNumber, inNumberFrames, ablPtr)
                if err == noErr {
                    b.processBuffer(ch0Ptr, count: frames)
                    b.ring.writeBatch(ch0Ptr, count: frames)
                }
                return err
            }
        }, inputProcRefCon: ctxPtr)
        AudioUnitSetProperty(inAU, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0, &inCB, UInt32(MemoryLayout<AURenderCallbackStruct>.size))

        guard AudioUnitInitialize(inAU) == noErr else {
            AudioComponentInstanceDispose(inAU)
            logMsg("ERROR: Input AudioUnitInitialize failed.")
            return false
        }

        var outAUOpt: AudioUnit?
        guard AudioComponentInstanceNew(halComp, &outAUOpt) == noErr, let outAU = outAUOpt else {
            AudioUnitUninitialize(inAU)
            AudioComponentInstanceDispose(inAU)
            logMsg("ERROR: Failed to create output AudioUnit.")
            return false
        }
        AudioUnitSetProperty(outAU, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &enableIO, UInt32(MemoryLayout<UInt32>.size))
        AudioUnitSetProperty(outAU, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &disableIO, UInt32(MemoryLayout<UInt32>.size))
        var outDev = outputID
        AudioUnitSetProperty(outAU, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &outDev, UInt32(MemoryLayout<AudioDeviceID>.size))

        var outASBD = AudioStreamBasicDescription(
            mSampleRate: sampleRate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved,
            mBytesPerPacket: 4,
            mFramesPerPacket: 1,
            mBytesPerFrame: 4,
            mChannelsPerFrame: 2,
            mBitsPerChannel: 32,
            mReserved: 0
        )
        AudioUnitSetProperty(outAU, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &outASBD, UInt32(MemoryLayout<AudioStreamBasicDescription>.size))

        var outCB = AURenderCallbackStruct(inputProc: { (inRefCon, _, _, _, inNumberFrames, ioData) -> OSStatus in
            guard let ioData = ioData else { return noErr }
            let b = Unmanaged<AudioBridge>.fromOpaque(inRefCon).takeUnretainedValue()
            let buffers = UnsafeMutableAudioBufferListPointer(ioData)
            let frames = Int(inNumberFrames)
            if buffers.count >= 2,
               let l = buffers[0].mData?.assumingMemoryBound(to: Float.self),
               let r = buffers[1].mData?.assumingMemoryBound(to: Float.self) {
                b.ring.readBatch(into: l, count: frames, outRight: r)
            } else if buffers.count >= 1,
                      let l = buffers[0].mData?.assumingMemoryBound(to: Float.self) {
                b.ring.readBatch(into: l, count: frames)
            }
            return noErr
        }, inputProcRefCon: ctxPtr)
        AudioUnitSetProperty(outAU, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &outCB, UInt32(MemoryLayout<AURenderCallbackStruct>.size))

        guard AudioUnitInitialize(outAU) == noErr else {
            AudioUnitUninitialize(inAU)
            AudioComponentInstanceDispose(inAU)
            AudioComponentInstanceDispose(outAU)
            logMsg("ERROR: Output AudioUnitInitialize failed.")
            return false
        }

        inputUnit = inAU
        outputUnit = outAU
        ring.reset()

        let s1 = AudioOutputUnitStart(inAU)
        let s2 = AudioOutputUnitStart(outAU)
        guard s1 == noErr && s2 == noErr else {
            logMsg("ERROR: AudioOutputUnitStart failed (in=\(s1), out=\(s2)).")
            stop()
            return false
        }
        return true
    }

    func stop() {
        if let inAU = inputUnit {
            AudioOutputUnitStop(inAU)
            AudioUnitUninitialize(inAU)
            AudioComponentInstanceDispose(inAU)
            inputUnit = nil
        }
        if let outAU = outputUnit {
            AudioOutputUnitStop(outAU)
            AudioUnitUninitialize(outAU)
            AudioComponentInstanceDispose(outAU)
            outputUnit = nil
        }
    }
}

// MARK: - Observable View Model

@MainActor
final class MicBoostController: ObservableObject {
    enum ConnectionState: Equatable {
        case active
        case paused
        case waiting
        case missingBlackHole
        case error
    }

    private let defaults = UserDefaults.standard
    private let keyGain = "gainDb"
    private let keyEnabled = "boostEnabled"
    private let keyAutoSwitch = "autoSwitchDefault"
    private let keyEq = "broadcastEqEnabled"
    private let keyComp = "compressorEnabled"
    private let keyInputName = "preferredInputName"

    @Published var gainDb: Float {
        didSet {
            let clamped = max(0, min(24, gainDb))
            if clamped != gainDb { gainDb = clamped; return }
            defaults.set(gainDb, forKey: keyGain)
            activeBridge?.setGainDb(gainDb)
        }
    }

    @Published var boostEnabled: Bool {
        didSet {
            defaults.set(boostEnabled, forKey: keyEnabled)
            evaluateDevices()
        }
    }

    @Published var eqEnabled: Bool {
        didSet {
            defaults.set(eqEnabled, forKey: keyEq)
            activeBridge?.setEqEnabled(eqEnabled)
        }
    }

    @Published var compressorEnabled: Bool {
        didSet {
            defaults.set(compressorEnabled, forKey: keyComp)
            activeBridge?.setCompressorEnabled(compressorEnabled)
        }
    }

    @Published var autoSwitchDefault: Bool {
        didSet {
            defaults.set(autoSwitchDefault, forKey: keyAutoSwitch)
            applyAutoSwitchPreference()
        }
    }

    @Published var preferredInputName: String {
        didSet {
            defaults.set(preferredInputName, forKey: keyInputName)
            evaluateDevices()
        }
    }

    @Published var availableInputs: [AudioInputDevice] = []
    @Published var activeInputName: String = ""
    @Published var state: ConnectionState = .waiting
    @Published var levelDb: Float = -54
    @Published var peakHoldDb: Float = -54

    private var activeBridge: AudioBridge?
    private var savedDefaultInput: AudioDeviceID?
    private var changedDefault = false
    private var pendingEval: DispatchWorkItem?
    private var meterTimer: Timer?
    private var holdFrames = 0

    init() {
        let d = UserDefaults.standard
        let initialGain = d.object(forKey: "gainDb") != nil ? max(0, min(24, d.float(forKey: "gainDb"))) : 12.0
        let initialEnabled = d.object(forKey: "boostEnabled") != nil ? d.bool(forKey: "boostEnabled") : true
        let initialEq = d.object(forKey: "broadcastEqEnabled") != nil ? d.bool(forKey: "broadcastEqEnabled") : true
        let initialComp = d.object(forKey: "compressorEnabled") != nil ? d.bool(forKey: "compressorEnabled") : true
        let initialAuto = d.object(forKey: "autoSwitchDefault") != nil ? d.bool(forKey: "autoSwitchDefault") : true
        let initialInput = d.string(forKey: "preferredInputName") ?? ""

        self.gainDb = initialGain
        self.boostEnabled = initialEnabled
        self.eqEnabled = initialEq
        self.compressorEnabled = initialComp
        self.autoSwitchDefault = initialAuto
        self.preferredInputName = initialInput

        installDeviceListener()
        installSignalHandlers()
        evaluateDevices()
    }

    var menuBarLabel: String {
        if gainDb == 0 { return "0" }
        return gainDb.truncatingRemainder(dividingBy: 1) == 0
            ? String(format: "+%d", Int(gainDb))
            : String(format: "+%.1f", gainDb)
    }

    var menuBarSymbol: String {
        switch state {
        case .active: return "mic.fill"
        case .paused: return "mic"
        default: return "mic.slash"
        }
    }

    var statusSubtitle: String {
        switch state {
        case .active:
            let shortName = activeInputName.isEmpty ? "Input" : activeInputName
            return "\(shortName) → BlackHole 2ch"
        case .paused:
            return "Boost paused"
        case .waiting:
            return preferredInputName.isEmpty
                ? "Waiting for external mic"
                : "Waiting for \(preferredInputName)"
        case .missingBlackHole:
            return "BlackHole 2ch not found"
        case .error:
            return "Audio bridge error"
        }
    }

    func selectInput(_ name: String) {
        preferredInputName = name
    }

    func startMetering() {
        meterTimer?.invalidate()
        meterTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 30.0, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.sampleMeter()
            }
        }
        RunLoop.main.add(meterTimer!, forMode: .common)
    }

    func stopMetering() {
        meterTimer?.invalidate()
        meterTimer = nil
    }

    private func sampleMeter() {
        guard let peak = activeBridge?.consumePeakOut(), state == .active else {
            levelDb = -54
            peakHoldDb = -54
            holdFrames = 0
            return
        }
        let minDb: Float = -54
        let db: Float = peak > 0.00001 ? max(minDb, min(0, 20.0 * log10f(peak))) : minDb
        if db >= levelDb {
            levelDb = db
        } else {
            levelDb = max(minDb, levelDb - 1.8)
        }
        if db >= peakHoldDb {
            peakHoldDb = db
            holdFrames = 28
        } else if holdFrames > 0 {
            holdFrames -= 1
        } else {
            peakHoldDb = max(levelDb, peakHoldDb - 0.9)
        }
    }

    func quit() {
        stopBridge(restoreDefault: true)
        NSApp.terminate(nil)
    }

    private func applyAutoSwitchPreference() {
        guard let bridge = activeBridge else { return }
        if autoSwitchDefault {
            if let cur = getDefaultInputDevice(), cur != bridge.outputID {
                savedDefaultInput = cur
            }
            if setDefaultInputDevice(bridge.outputID) {
                changedDefault = true
            }
        } else if changedDefault {
            restoreDefaultInput()
        }
    }

    private func installDeviceListener() {
        var devAddr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDevices,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &devAddr, DispatchQueue.main) { [weak self] _, _ in
            Task { @MainActor [weak self] in
                self?.scheduleEvaluate(delay: 1.0)
            }
        }
    }

    private func installSignalHandlers() {
        signal(SIGTERM, SIG_IGN)
        signal(SIGINT, SIG_IGN)
        let term = DispatchSource.makeSignalSource(signal: SIGTERM, queue: .main)
        term.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.stopBridge(restoreDefault: true)
                exit(0)
            }
        }
        term.resume()
        let intr = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
        intr.setEventHandler { [weak self] in
            Task { @MainActor [weak self] in
                self?.stopBridge(restoreDefault: true)
                exit(0)
            }
        }
        intr.resume()
    }

    private func scheduleEvaluate(delay: TimeInterval) {
        pendingEval?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor [weak self] in
                self?.evaluateDevices()
            }
        }
        pendingEval = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func resolveTargetInput(from inputs: [AudioInputDevice]) -> AudioInputDevice? {
        if !preferredInputName.isEmpty {
            return inputs.first { $0.name == preferredInputName }
                ?? inputs.first { $0.name.localizedCaseInsensitiveContains(preferredInputName) }
        }
        // Auto mode: prefer an external USB/Thunderbolt interface (never hijack built-in mic silently)
        if let external = inputs.first(where: { !$0.isBuiltIn }) {
            return external
        }
        return nil
    }

    private func evaluateDevices() {
        let inputs = listInputDevices()
        availableInputs = inputs

        guard boostEnabled else {
            stopBridge(restoreDefault: true)
            state = .paused
            return
        }

        let targetInput = resolveTargetInput(from: inputs)
        let outputID = findDeviceID(nameContains: "BlackHole 2ch")

        if let input = targetInput, let outID = outputID {
            if let existing = activeBridge, existing.inputID == input.id && existing.outputID == outID {
                activeInputName = input.name
                state = .active
                return
            }
            stopBridge(restoreDefault: false)

            let sr = getNominalSampleRate(input.id)
            let bridge = AudioBridge(
                inputID: input.id,
                outputID: outID,
                inputChannels: input.channels,
                gainDb: gainDb,
                eqEnabled: eqEnabled,
                compressorEnabled: compressorEnabled,
                sampleRate: sr
            )
            if bridge.start() {
                activeBridge = bridge
                activeInputName = input.name
                logMsg("ACTIVE: \(input.name) (\(input.channels)ch) -> \(String(format: "%+.1f", gainDb)) dB, EQ=\(eqEnabled), Comp=\(compressorEnabled) -> \(getDeviceName(outID)) @ \(Int(sr)) Hz")
                if autoSwitchDefault {
                    if let cur = getDefaultInputDevice(), cur != outID {
                        savedDefaultInput = cur
                    }
                    if setDefaultInputDevice(outID) {
                        changedDefault = true
                        logMsg("Set macOS default input to \(getDeviceName(outID)).")
                    }
                }
                state = .active
            } else {
                state = .error
            }
        } else {
            if activeBridge != nil {
                logMsg("Input disconnected — stopping boost.")
                stopBridge(restoreDefault: true)
            }
            activeInputName = ""
            state = targetInput == nil ? .waiting : .missingBlackHole
        }
    }

    private func restoreDefaultInput() {
        if let saved = savedDefaultInput, deviceExists(saved) {
            _ = setDefaultInputDevice(saved)
            logMsg("Restored default input to \(getDeviceName(saved)).")
        } else if let builtIn = listInputDevices().first(where: { $0.isBuiltIn }) {
            _ = setDefaultInputDevice(builtIn.id)
            logMsg("Restored default input to \(builtIn.name).")
        }
        changedDefault = false
        savedDefaultInput = nil
    }

    private func stopBridge(restoreDefault: Bool) {
        activeBridge?.stop()
        activeBridge = nil
        if restoreDefault && changedDefault {
            restoreDefaultInput()
        }
    }
}

// MARK: - SwiftUI Control Center View

struct LevelMeterBar: View {
    let levelDb: Float
    let peakHoldDb: Float
    let active: Bool

    private let minDb: Float = -54
    private let maxDb: Float = 0

    private var levelFraction: CGFloat {
        guard active else { return 0 }
        return CGFloat(max(0, min(1, (levelDb - minDb) / (maxDb - minDb))))
    }

    private var peakFraction: CGFloat {
        guard active, peakHoldDb > minDb + 1 else { return 0 }
        return CGFloat(max(0, min(1, (peakHoldDb - minDb) / (maxDb - minDb))))
    }

    private var barColor: Color {
        if peakHoldDb >= -1.5 { return .red }
        if levelDb >= -6.0 { return .orange }
        if levelDb >= -22.0 { return .green }
        return .blue.opacity(0.8)
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.10))

                if levelFraction > 0.005 {
                    Capsule()
                        .fill(barColor.gradient)
                        .frame(width: max(6, w * levelFraction))
                }

                // Sweet-spot markers at -20 dB and -6 dB
                ForEach([-20.0, -6.0] as [Float], id: \.self) { tick in
                    let x = w * CGFloat((tick - minDb) / (maxDb - minDb))
                    Rectangle()
                        .fill(Color.primary.opacity(0.22))
                        .frame(width: 1, height: 12)
                        .offset(x: x)
                }

                // Peak hold marker
                if peakFraction > 0.01 {
                    Capsule()
                        .fill(Color.primary.opacity(0.75))
                        .frame(width: 2.5, height: 10)
                        .offset(x: max(0, min(w - 2.5, w * peakFraction - 1.25)))
                }
            }
        }
        .frame(height: 10)
    }
}

struct SettingToggleRow: View {
    let symbol: String
    let title: String
    let subtitle: String
    @Binding var isOn: Bool

    var body: some View {
        HStack(spacing: 10) {
            ZStack {
                Circle()
                    .fill(isOn ? Color.accentColor.opacity(0.16) : Color.primary.opacity(0.08))
                    .frame(width: 28, height: 28)
                Image(systemName: symbol)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(isOn ? Color.accentColor : Color.secondary)
            }

            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.system(size: 13, weight: .medium))
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            Spacer(minLength: 8)

            Toggle("", isOn: $isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
        }
        .padding(.vertical, 3)
        .contentShape(Rectangle())
    }
}

struct PresetPillBar: View {
    @ObservedObject var controller: MicBoostController
    let presets: [Float]
    let presetNamespace: Namespace.ID
    let smoothSpring: Animation

    var body: some View {
        if #available(macOS 26.0, *) {
            GlassEffectContainer(spacing: 6) {
                pillsRow(useGlass: true)
            }
        } else {
            pillsRow(useGlass: false)
        }
    }

    @ViewBuilder
    private func pillsRow(useGlass: Bool) -> some View {
        HStack(spacing: 6) {
            ForEach(presets, id: \.self) { preset in
                let isSelected = abs(controller.gainDb - preset) < 0.25
                let baseButton = Button {
                    withAnimation(smoothSpring) {
                        controller.gainDb = preset
                    }
                } label: {
                    Text(preset == 0 ? "0" : "+\(Int(preset))")
                        .font(.system(size: 11, weight: isSelected ? .semibold : .medium).monospacedDigit())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.plain)
                .foregroundStyle(isSelected ? Color.white : Color.primary)
                .background {
                    if isSelected {
                        Capsule()
                            .fill(Color.accentColor)
                            .matchedGeometryEffect(id: "presetPill", in: presetNamespace)
                    } else if !useGlass {
                        Capsule()
                            .fill(Color.primary.opacity(0.08))
                    }
                }

                if useGlass, #available(macOS 26.0, *) {
                    baseButton.glassEffect(isSelected ? .identity : .regular, in: .capsule)
                } else {
                    baseButton
                }
            }
        }
    }
}

struct MicBoostPopoverView: View {
    @ObservedObject var controller: MicBoostController
    @Namespace private var presetNamespace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    private let presets: [Float] = [0, 6, 12, 16, 20]

    private var smoothSpring: Animation {
        reduceMotion ? .easeOut(duration: 0.15) : .spring(response: 0.28, dampingFraction: 1.0)
    }

    private var dbReadout: String {
        guard controller.state == .active, controller.peakHoldDb > -53.5 else { return "−∞ dB" }
        return String(format: "%.1f dB", controller.peakHoldDb)
    }

    private var gainReadout: String {
        controller.gainDb == 0 ? "0.0 dB" : String(format: "%+.1f dB", controller.gainDb)
    }

    private var statusDotColor: Color {
        switch controller.state {
        case .active: return .green
        case .paused: return .secondary
        case .waiting: return .orange
        case .missingBlackHole, .error: return .red
        }
    }

    var body: some View {
        VStack(spacing: 12) {
            // Header with Master Boost Toggle & Input Device Picker
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill(controller.state == .active ? Color.accentColor.opacity(0.18) : Color.primary.opacity(0.08))
                        .frame(width: 32, height: 32)
                    Image(systemName: controller.menuBarSymbol)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(controller.state == .active ? Color.accentColor : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text("Mic Boost")
                        .font(.system(size: 14, weight: .semibold))
                    Menu {
                        Button {
                            controller.selectInput("")
                        } label: {
                            HStack {
                                Text("Auto (first external mic)")
                                if controller.preferredInputName.isEmpty {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                        if !controller.availableInputs.isEmpty {
                            Divider()
                            ForEach(controller.availableInputs) { dev in
                                Button {
                                    controller.selectInput(dev.name)
                                } label: {
                                    HStack {
                                        Text(dev.name)
                                        if controller.preferredInputName == dev.name {
                                            Image(systemName: "checkmark")
                                        }
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(statusDotColor)
                                .frame(width: 6, height: 6)
                            Text(controller.statusSubtitle)
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Image(systemName: "chevron.up.chevron.down")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize(horizontal: false, vertical: true)
                }

                Spacer()

                Toggle("Boost", isOn: $controller.boostEnabled)
                    .toggleStyle(.switch)
                    .labelsHidden()
                    .controlSize(.small)
            }

            // Level Meter + Gain + Presets
            VStack(alignment: .leading, spacing: 10) {
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text("OUTPUT LEVEL")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.4)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(dbReadout)
                            .font(.system(size: 11, weight: .semibold).monospacedDigit())
                            .foregroundStyle(controller.peakHoldDb >= -1.5 ? .red : .secondary)
                    }
                    LevelMeterBar(
                        levelDb: controller.levelDb,
                        peakHoldDb: controller.peakHoldDb,
                        active: controller.state == .active
                    )
                }

                Divider().opacity(0.4)

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("DIGITAL GAIN")
                            .font(.system(size: 10, weight: .semibold))
                            .tracking(0.4)
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(gainReadout)
                            .font(.system(size: 12, weight: .semibold).monospacedDigit())
                            .foregroundStyle(Color.accentColor)
                    }

                    Slider(
                        value: Binding(
                            get: { Double(controller.gainDb) },
                            set: { controller.gainDb = (Float($0) * 2.0).rounded() / 2.0 }
                        ),
                        in: 0...24
                    )
                    .controlSize(.small)

                    PresetPillBar(
                        controller: controller,
                        presets: presets,
                        presetNamespace: presetNamespace,
                        smoothSpring: smoothSpring
                    )
                }
            }
            .padding(12)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.05))
            }
            .opacity(controller.boostEnabled ? 1.0 : 0.45)
            .animation(smoothSpring, value: controller.boostEnabled)

            // Switches Section
            VStack(spacing: 6) {
                SettingToggleRow(
                    symbol: "waveform",
                    title: "Broadcast EQ",
                    subtitle: "Tuned for dynamic mics",
                    isOn: $controller.eqEnabled
                )
                Divider().opacity(0.35).padding(.leading, 38)
                SettingToggleRow(
                    symbol: "dial.medium",
                    title: "Even Volume",
                    subtitle: "Gentle 3:1 voice compressor",
                    isOn: $controller.compressorEnabled
                )
                Divider().opacity(0.35).padding(.leading, 38)
                SettingToggleRow(
                    symbol: "arrow.triangle.2.circlepath",
                    title: "Auto-Switch Input",
                    subtitle: "Use BlackHole when connected",
                    isOn: $controller.autoSwitchDefault
                )
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(reduceTransparency ? Color(nsColor: .controlBackgroundColor) : Color.primary.opacity(0.05))
            }
            .opacity(controller.boostEnabled ? 1.0 : 0.65)
            .animation(smoothSpring, value: controller.boostEnabled)

            // Footer
            HStack {
                Text("Preamp ~80% · Soft limiter on")
                    .font(.system(size: 10.5))
                    .foregroundStyle(.tertiary)
                Spacer()
                quitButton
            }
            .padding(.horizontal, 4)
        }
        .padding(14)
        .frame(width: 296)
        .onAppear {
            controller.startMetering()
        }
        .onDisappear {
            controller.stopMetering()
        }
    }

    @ViewBuilder
    private var quitButton: some View {
        let btn = Button("Quit") {
            controller.quit()
        }
        .controlSize(.small)
        .keyboardShortcut("q", modifiers: .command)

        if #available(macOS 26.0, *) {
            btn.buttonStyle(.glass).tint(.clear)
        } else {
            btn.buttonStyle(.bordered)
        }
    }
}

// MARK: - App Entry Point

@main
struct MicBoostMainApp: App {
    @StateObject private var controller = MicBoostController()

    var body: some Scene {
        MenuBarExtra {
            MicBoostPopoverView(controller: controller)
        } label: {
            HStack(spacing: 3) {
                Image(systemName: controller.menuBarSymbol)
                if controller.state == .active {
                    Text(controller.menuBarLabel)
                        .font(.system(size: 11, weight: .medium).monospacedDigit())
                }
            }
        }
        .menuBarExtraStyle(.window)
    }
}
