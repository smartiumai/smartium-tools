//
//  LTCGenerator.swift
//  SmartiumTools
//
//  Gerador dinâmico de LTC (SMPTE 12M) — código vira áudio, sem arquivo pronto.
//  Biphase-mark, 80 bits por frame, sample rate do motor de áudio.
//  App-only: envolto em `#if SMARTIUM_APP` para não entrar na extensão.
//

#if SMARTIUM_APP

import Foundation

// MARK: - Timecode

nonisolated struct LTCTimecode: Equatable, Sendable, CustomStringConvertible {
    var hours: Int
    var minutes: Int
    var seconds: Int
    var frames: Int
    var dropFrame: Bool

    init(hours: Int = 1, minutes: Int = 0, seconds: Int = 0, frames: Int = 0, dropFrame: Bool = false) {
        self.hours = hours
        self.minutes = minutes
        self.seconds = seconds
        self.frames = frames
        self.dropFrame = dropFrame
    }

    /// Convenção de evento: começa em 01:00:00:00.
    static let showStart = LTCTimecode(hours: 1)

    var description: String {
        String(format: "%02d:%02d:%02d%@%02d",
               hours, minutes, seconds,
               dropFrame ? ";" : ":", frames)
    }

    /// Avança um frame em rate nominal (24/25/30). Drop-frame fica só na flag.
    func advanced(byFrames count: Int = 1, nominalFPS: Int) -> LTCTimecode {
        var f = frames + count
        var s = seconds, m = minutes, h = hours
        if f >= nominalFPS { s += f / nominalFPS; f %= nominalFPS }
        if s >= 60 { m += s / 60; s %= 60 }
        if m >= 60 { h += m / 60; m %= 60 }
        h %= 24
        return LTCTimecode(hours: h, minutes: m, seconds: s, frames: f, dropFrame: dropFrame)
    }
}

// MARK: - Bits

nonisolated enum LTCBits {
    static let perFrame = 80
    /// Sync word SMPTE: 0011 1111 1111 1101 nos bits 64..79.
    static let sync: [UInt8] = [0,0,1,1, 1,1,1,1, 1,1,1,1, 1,1,0,1]

    /// 80 bits do frame, LSB primeiro em cada nibble BCD.
    static func frame(for tc: LTCTimecode, nominalFPS: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: perFrame)

        func put(_ value: Int, at start: Int, count: Int) {
            for i in 0..<count { b[start + i] = UInt8((value >> i) & 1) }
        }

        // 0..5 frame units/tens, 6 drop, 7 color
        put(tc.frames % 10, at: 0, count: 4)
        put((tc.frames / 10) % 10, at: 4, count: 2)
        b[6] = tc.dropFrame ? 1 : 0

        // 8..14 seconds
        put(tc.seconds % 10, at: 8, count: 4)
        put((tc.seconds / 10) % 10, at: 12, count: 3)

        // 16..22 minutes
        put(tc.minutes % 10, at: 16, count: 4)
        put((tc.minutes / 10) % 10, at: 20, count: 3)

        // 24..29 hours
        put(tc.hours % 10, at: 24, count: 4)
        put((tc.hours / 10) % 10, at: 28, count: 2)

        // 32..63 user bits: zerados
        for i in 0..<sync.count { b[64 + i] = sync[i] }
        return b
    }
}

// MARK: - Gerador

/// Gera amostras de LTC (biphase-mark) para qualquer sample rate.
/// Não aloca no caminho de render além da troca de frame (a cada 80 bits).
final class LTCGenerator {
    let sampleRate: Double
    /// Frame rate nominal: 24, 25, 30. (29.97 usa 30 + dropFrame na flag.)
    let nominalFPS: Int
    var amplitude: Float

    private(set) var startTimecode: LTCTimecode
    private var bits: [UInt8]
    private var bitIndex = 0
    private var cellIndex: UInt64 = 0
    private var bitPhase: Double = 0
    private var frameOffset = 0

    private var bitsPerSample: Double { Double(nominalFPS * LTCBits.perFrame) / sampleRate }

    init(sampleRate: Double = 48_000,
         fps: Int = 25,
         start: LTCTimecode = .showStart,
         amplitude: Float = 0.5) {
        self.sampleRate = sampleRate
        self.nominalFPS = fps
        self.startTimecode = start
        self.amplitude = amplitude
        self.bits = LTCBits.frame(for: start, nominalFPS: fps)
    }

    /// Timecode correspondente ao frame sendo emitido agora.
    var currentTimecode: LTCTimecode {
        startTimecode.advanced(byFrames: frameOffset, nominalFPS: nominalFPS)
    }

    func setStart(_ tc: LTCTimecode) {
        startTimecode = tc
        frameOffset = 0
        bitIndex = 0
        cellIndex = 0
        bitPhase = 0
        bits = LTCBits.frame(for: tc, nominalFPS: nominalFPS)
    }

    /// Preenche `frameCount` amostras mono em [-amplitude, +amplitude].
    func render(into buffer: UnsafeMutablePointer<Float>, frameCount: Int) {
        let step = bitsPerSample
        for i in 0..<frameCount {
            bitPhase += step
            while bitPhase >= 1.0 {
                bitPhase -= 1.0
                advanceBit()
            }
            var v: Float = (cellIndex % 2 == 0) ? 1 : -1
            if bits[bitIndex] == 1 && bitPhase >= 0.5 { v = -v }
            buffer[i] = v * amplitude
        }
    }

    /// Versão que devolve array (fora do caminho de tempo real).
    func render(seconds: Double) -> [Float] {
        let n = Int(seconds * sampleRate)
        var out = [Float](repeating: 0, count: n)
        out.withUnsafeMutableBufferPointer { p in
            if let base = p.baseAddress { render(into: base, frameCount: n) }
        }
        return out
    }

    private func advanceBit() {
        bitIndex += 1
        cellIndex &+= 1
        if bitIndex == LTCBits.perFrame {
            bitIndex = 0
            frameOffset += 1
            bits = LTCBits.frame(for: currentTimecode, nominalFPS: nominalFPS)
        }
    }
}

// MARK: - WAV (para teste/QA)

#if canImport(AVFoundation)
import AVFoundation

extension LTCGenerator {
    /// Escreve um WAV mono float32 com `seconds` de LTC.
    func writeWAV(to url: URL, seconds: Double) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: format.settings,
                                   commonFormat: .pcmFormatFloat32, interleaved: false)
        let total = AVAudioFrameCount(seconds * sampleRate)
        let chunk = 4096
        var remaining = Int(total)

        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(chunk))!
        var scratch = [Float](repeating: 0, count: chunk)

        while remaining > 0 {
            let n = min(chunk, remaining)
            scratch.withUnsafeMutableBufferPointer { p in
                render(into: p.baseAddress!, frameCount: n)
            }
            buffer.frameLength = AVAudioFrameCount(n)
            if let ch = buffer.floatChannelData?[0] {
                scratch.withUnsafeBufferPointer { src in
                    ch.update(from: src.baseAddress!, count: n)
                }
            }
            try file.write(from: buffer)
            remaining -= n
        }
    }
}

/// Player simples: toca LTC contínuo num device de saída.
final class LTCPlayer {
    private let engine = AVAudioEngine()
    private let generator: LTCGenerator
    private var node: AVAudioSourceNode?

    init(generator: LTCGenerator) { self.generator = generator }

    func start() throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: generator.sampleRate, channels: 1)!
        let node = AVAudioSourceNode { [generator] _, _, frameCount, audioBufferList -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let mData = abl[0].mData else { return noErr }
            generator.render(into: mData.assumingMemoryBound(to: Float.self), frameCount: Int(frameCount))
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: [AVAudioConnectionPoint(node: engine.mainMixerNode, bus: 0)], fromBus: 0, format: format)
        self.node = node
        try engine.start()
    }

    func stop() {
        engine.stop()
        if let node { engine.detach(node) }
        node = nil
    }
}
#endif

#endif
