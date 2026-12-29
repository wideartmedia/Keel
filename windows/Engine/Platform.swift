// Autor: Sebastian Jętczak
// Copyright © Sebastian Jętczak. Wszelkie prawa zastrzeżone.

import Foundation
import KeelCore
import KeelNative

public enum EngineError: Error, Equatable {
    case noGPU, renderFailed, noDecoder, noEncoder, cannotReplaceSource, folderNotWritable
    case noSpace(needed: Int64)
    case exportFailed(Failure)

    public enum Failure: String, Sendable { case emptyRange, start, decoding, writing, frame }
}

func check(_ status: Int32) throws {
    switch KNStatus(rawValue: KNStatus.RawValue(status)) {
    case KN_OK, KN_END: return
    case KN_NO_GPU: throw EngineError.noGPU
    case KN_UNREADABLE: throw ClipError.unreadable
    case KN_NO_DECODER: throw EngineError.noDecoder
    case KN_DECODING: throw ClipError.damaged(.decoding)
    case KN_NO_ENCODER: throw EngineError.noEncoder
    case KN_WRITING: throw EngineError.exportFailed(.writing)
    case KN_FRAME: throw EngineError.exportFailed(.frame)
    default: throw EngineError.renderFailed
    }
}

/// Znacznik przerwania pracy, sprawdzany między klatkami.
public final class Cancellation: @unchecked Sendable {
    private let lock = NSLock()
    private var stopped = false, held = false
    public init() {}
    public var isCancelled: Bool { lock.withLock { stopped } }
    public func cancel() { lock.withLock { stopped = true } }
    public var isPaused: Bool {
        get { lock.withLock { held } }
        set { lock.withLock { held = newValue } }
    }
    func check() throws { if isCancelled { throw CancellationError() } }
    func waitWhilePaused() throws {
        while isPaused {
            try check()
            Thread.sleep(forTimeInterval: 0.05)
        }
        try check()
    }
}

public final class Device: @unchecked Sendable {
    let handle: OpaquePointer

    public init() throws {
        var created: OpaquePointer?
        try KeelWindows.check(Int32(kn_device_create(&created)))
        guard let created else { throw EngineError.noGPU }
        handle = created
    }

    deinit { kn_device_release(handle) }

    public var name: String {
        var buffer = [CChar](repeating: 0, count: 256)
        kn_device_name(handle, &buffer, Int32(buffer.count))
        return String(cString: buffer)
    }
}

public final class Frame: @unchecked Sendable {
    let handle: OpaquePointer
    let device: Device
    init(_ handle: OpaquePointer, _ device: Device) { (self.handle, self.device) = (handle, device) }
    deinit { kn_frame_release(handle) }

    public func luma(_ width: Int, _ height: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height)
        try check(Int32(kn_frame_luma(device.handle, handle, Int32(width), Int32(height), &bytes)))
        return bytes
    }

    public func color(_ width: Int, _ height: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        try check(Int32(kn_frame_color(device.handle, handle, Int32(width), Int32(height), &bytes)))
        return bytes
    }
}

public final class VideoReader {
    let handle: OpaquePointer
    let device: Device
    public let info: KNVideoInfo

    public init(_ url: URL, device: Device) throws {
        var opened: OpaquePointer?
        try check(Int32(kn_reader_open(device.handle, url.path, &opened)))
        guard let opened else { throw ClipError.unreadable }
        var info = KNVideoInfo()
        kn_reader_info(opened, &info)
        (handle, self.device, self.info) = (opened, device, info)
    }

    deinit { kn_reader_close(handle) }

    public func seek(_ seconds: Double) throws { try check(Int32(kn_reader_seek(handle, max(seconds, 0)))) }

    /// Czas następnej klatki albo nil na końcu filmu.
    public func next() throws -> Double? {
        var time = 0.0
        let status = Int32(kn_reader_next(handle, &time))
        try check(status)
        return status == Int32(KN_END.rawValue) ? nil : time
    }

    public func frame() throws -> Frame {
        var frame: OpaquePointer?
        try check(Int32(kn_reader_frame(handle, &frame)))
        guard let frame else { throw EngineError.renderFailed }
        return Frame(frame, device)
    }
}
