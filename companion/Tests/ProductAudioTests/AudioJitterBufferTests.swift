import Foundation
import ProductAudio

func makeAudioFrame(
    sequence: UInt16,
    rate: AudioSampleRate = .hz24000,
    flags: AudioFrameFlags = [],
    predictor: Int16 = 0
) throws -> AudioWireFrame {
    var bytes = [UInt8](repeating: 0, count: 8 + rate.payloadLength)
    bytes[0] = AudioWireFrame.protocolVersion
    bytes[1] = flags.rawValue
    bytes[2] = UInt8(sequence & 0xFF)
    bytes[3] = UInt8(sequence >> 8)
    bytes[4] = rate.rawValue
    bytes[5] = UInt8(rate.durationMilliseconds)
    bytes[6] = UInt8(rate.payloadLength & 0xFF)
    bytes[7] = UInt8(rate.payloadLength >> 8)
    let predictorBits = UInt16(bitPattern: predictor)
    bytes[8] = UInt8(predictorBits & 0xFF)
    bytes[9] = UInt8(predictorBits >> 8)
    return try AudioWireFrame(data: Data(bytes))
}

func testJitterBufferOrdersFramesAndInsertsOneFrameOfSilence() throws {
    var jitter = AudioJitterBuffer(targetDepthFrames: 6, capacity: 16)
    var output: [AudioJitterOutput] = []
    for sequence: UInt16 in [0, 2, 3, 4, 5, 6, 7] {
        let result = jitter.push(try makeAudioFrame(
            sequence: sequence,
            flags: sequence == 0 ? [.start] : []
        ))
        if let emitted = result.output {
            output.append(emitted)
        }
    }

    assert(jitter.targetDepthMilliseconds == 114)
    assert(output.count == 2)
    guard case .frame(let first) = output[0] else {
        return assertionFailure("first output must be frame")
    }
    assert(first.sequence == 0)
    guard case .silence(let rate) = output[1] else {
        return assertionFailure("missing sequence must produce silence")
    }
    assert(rate == .hz24000)
}

func testJitterBufferIgnoresDuplicateLateAndWrapsSequence() throws {
    var jitter = AudioJitterBuffer(targetDepthFrames: 6, capacity: 16)
    let first = jitter.push(try makeAudioFrame(
        sequence: 65_533,
        flags: [.start]
    ))
    assert(first.disposition == .accepted)
    let duplicate = jitter.push(try makeAudioFrame(
        sequence: 65_533
    ))
    assert(duplicate.disposition == .duplicate)

    var emitted: [UInt16] = []
    for sequence: UInt16 in [65_534, 65_535, 0, 1, 2, 3, 4, 5] {
        let result = jitter.push(try makeAudioFrame(sequence: sequence))
        if case .frame(let frame)? = result.output {
            emitted.append(frame.sequence)
        }
    }
    assert(emitted.prefix(4) == [65_533, 65_534, 65_535, 0])
    let late = jitter.push(try makeAudioFrame(
        sequence: 65_535
    ))
    assert(late.disposition == .late)
}

func testJitterBufferFlushesOnStartDiscontinuityAndRateChange() throws {
    var jitter = AudioJitterBuffer(targetDepthFrames: 8, capacity: 16)
    for sequence: UInt16 in 10...13 {
        _ = jitter.push(try makeAudioFrame(sequence: sequence))
    }
    assert(jitter.pendingFrameCount == 4)

    let discontinuity = jitter.push(try makeAudioFrame(
        sequence: 100,
        flags: [.discontinuity]
    ))
    assert(discontinuity.didReset)
    assert(discontinuity.output == nil)
    assert(jitter.pendingFrameCount == 1)

    let rateChange = jitter.push(try makeAudioFrame(
        sequence: 200,
        rate: .hz16000
    ))
    assert(rateChange.didReset)
    assert(jitter.pendingFrameCount == 1)
    assert(jitter.targetDepthMilliseconds == 224)
}

func testLongSparseLossAndConfirmedWindowJump() throws {
    var jitter = AudioJitterBuffer()
    var gaps = 0
    var frames = 0
    for n in 0..<10_000 where n == 0 || n % 200 != 0 {
        let value = jitter.push(try makeAudioFrame(
            sequence: UInt16(n), flags: n == 0 ? [.start] : []
        ))
        precondition(value.disposition == .accepted && value.didReset == (n == 0))
        for output in [value.output, value.catchUpOutput] {
            switch output {
            case .frame: frames += 1
            case .silence: gaps += 1
            case nil: break
            }
        }
        precondition(jitter.pendingFrameCount <= jitter.targetDepthFrames)
    }
    precondition(gaps == 49 && frames == 9_944)
    let isolated = jitter.push(try makeAudioFrame(sequence: 12_000))
    precondition(isolated.disposition == .outsideWindow && !isolated.didReset)
    let valid = jitter.push(try makeAudioFrame(sequence: 10_000))
    precondition(valid.disposition == .accepted && !valid.didReset)
    _ = jitter.push(try makeAudioFrame(sequence: 12_000))
    let jumped = jitter.push(try makeAudioFrame(sequence: 12_001))
    precondition(jumped.didReset && jitter.pendingFrameCount == 1)
    for sequence: UInt16 in 12_002...12_008 {
        let output = jitter.push(try makeAudioFrame(sequence: sequence))
        if sequence == 12_008 {
            precondition(output.output != nil)
        }
    }
}
