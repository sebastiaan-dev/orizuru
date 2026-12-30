import Foundation

/// A line to the browser button, kept inside this Mac by a socket only you can open. Messages look the way browsers
/// send them to apps: four bytes with the length, then JSON.
public final class Wire: @unchecked Sendable {
    /// More than any page or part of a PDF. Something longer isn't the button.
    static let limit = 128 << 20

    private let socket: Int32
    private let sending = NSLock()

    init(socket: Int32) { self.socket = socket }
    deinit { close(socket) }

    /// Waits for the next message, or returns nil once the other side has gone.
    public func next() -> Data? {
        guard let head = read(4) else { return nil }
        let length = head.withUnsafeBytes { Int($0.loadUnaligned(as: UInt32.self)) }
        return length <= Self.limit ? read(length) : nil
    }

    public func send(_ message: Data) {
        sending.withLock { _ = Self.write(Self.framed(message), to: socket) }
    }

    static func framed(_ message: Data) -> Data { withUnsafeBytes(of: UInt32(message.count)) { Data($0) } + message }

    private func read(_ count: Int) -> Data? {
        var data = Data(count: count), done = 0
        while done < count {
            let got = data.withUnsafeMutableBytes { Darwin.read(socket, $0.baseAddress! + done, count - done) }
            if got < 0, errno == EINTR { continue }
            guard got > 0 else { return nil }
            done += got
        }
        return data
    }

    static func write(_ data: Data, to file: Int32) -> Bool {
        data.withUnsafeBytes { bytes in
            var done = 0
            while done < bytes.count {
                let put = Darwin.write(file, bytes.baseAddress! + done, bytes.count - done)
                if put < 0, errno == EINTR { continue }
                guard put > 0 else { return false }
                done += put
            }
            return true
        }
    }

    // MARK: Making one

    public static func address(in folder: URL) -> String { folder.appending(path: "browser.sock").path }

    /// Calls `serve` on a thread of its own for everyone who connects.
    public static func listen(at path: String, _ serve: @escaping @Sendable (Wire) -> Void) throws {
        let door = try open()
        unlink(path)
        let bound = try with(path) { bind(door, $0, $1) }
        guard bound == 0, chmod(path, 0o600) == 0, Darwin.listen(door, 8) == 0 else {
            defer { close(door) }
            throw POSIXError(.init(rawValue: errno) ?? .EIO)
        }
        Thread.detachNewThread {
            while true {
                let caller = accept(door, nil, nil)
                if caller < 0 { if errno == EINTR || errno == ECONNABORTED { continue } else { return } }
                quiet(caller)
                let wire = Wire(socket: caller)
                Thread.detachNewThread { serve(wire) }
            }
        }
    }

    /// Nil when nobody is listening.
    static func connect(to path: String) -> Int32? {
        guard let socket = try? open() else { return nil }
        if (try? with(path) { Darwin.connect(socket, $0, $1) }) == 0 { return socket }
        close(socket)
        return nil
    }

    private static func open() throws -> Int32 {
        let socket = Darwin.socket(AF_UNIX, SOCK_STREAM, 0)
        guard socket >= 0 else { throw POSIXError(.init(rawValue: errno) ?? .EIO) }
        quiet(socket)
        return socket
    }

    /// Someone hanging up is no reason to crash.
    private static func quiet(_ socket: Int32) {
        var on: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    }

    private static func with(_ path: String, _ work: (UnsafePointer<sockaddr>, socklen_t) -> Int32) throws -> Int32 {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8CString)
        guard bytes.count <= MemoryLayout.size(ofValue: address.sun_path) else { throw POSIXError(.ENAMETOOLONG) }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: bytes.map(UInt8.init(bitPattern:))) }
        return withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { work($0, socklen_t(MemoryLayout<sockaddr_un>.size)) } }
    }
}

/// What the browser starts when the button is pressed. It opens Orizuru if needed and passes everything on.
public enum Bridge {
    public static func run() -> Int32 {
        signal(SIGPIPE, SIG_IGN)
        guard let orizuru = reach() else {
            _ = Wire.write(Wire.framed(Data(#"{"problem":"Orizuru didn't open. Open it yourself and try again."}"#.utf8)), to: STDOUT_FILENO)
            return 1
        }
        // Whichever side stops first ends it.
        Thread.detachNewThread { pass(from: orizuru, to: STDOUT_FILENO); exit(0) }
        pass(from: STDIN_FILENO, to: orizuru)
        return 0
    }

    private static func reach() -> Int32? {
        let path = Wire.address(in: .orizuru)
        if let socket = Wire.connect(to: path) { return socket }
        // Behind the browser, so you can keep reading.
        let open = Process()
        open.executableURL = URL(filePath: "/usr/bin/open")
        open.arguments = ["-g", Bundle.main.bundlePath] + (ProcessInfo.processInfo.environment["ORIZURU_DATA"].map { ["--env", "ORIZURU_DATA=\($0)"] } ?? [])
        // Its words would end up among the messages.
        (open.standardOutput, open.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        guard (try? open.run()) != nil else { return nil }
        for _ in 0..<200 {
            usleep(100_000)
            if let socket = Wire.connect(to: path) { return socket }
        }
        return nil
    }

    private static func pass(from: Int32, to: Int32) {
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        while true {
            let got = read(from, &buffer, buffer.count)
            if got < 0, errno == EINTR { continue }
            guard got > 0, Wire.write(Data(buffer[..<got]), to: to) else { return }
        }
    }
}

extension URL {
    /// Where Orizuru keeps everything. `ORIZURU_DATA` gives it a library of its own.
    public static var orizuru: URL { ProcessInfo.processInfo.environment["ORIZURU_DATA"].map { URL(filePath: $0) } ?? .applicationSupportDirectory.appending(path: "Orizuru") }
}
