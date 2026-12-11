//
//  PTZCommand.swift
//  SmartiumTools
//

#if SMARTIUM_APP && os(macOS)

import Foundation

/// Um alvo de PTZ normalizado: pan/tilt em -1...1 e velocidade 0...1.
nonisolated struct PTZCommand: Sendable, Equatable {
    enum Kind: String, Sendable {
        case absolute
        case stop
    }

    var kind: Kind
    var pan: Double
    var tilt: Double
    var speed: Double

    static let stopped = PTZCommand(kind: .stop, pan: 0, tilt: 0, speed: 0)
}

#endif
