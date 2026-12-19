// Measures how fast a mounted drive reads and writes. Everything is done in a
// hidden folder on the drive that is removed afterwards.

import Foundation

struct SpeedRow: Identifiable, Equatable {
    let key: String             // seqwrite | seqread | randread | randwrite | create | delete
    let value: Double
    var id: String { key }

    var title: String {
        switch key {
        case "seqwrite": return L("Large file, write")
        case "seqread": return L("Large file, read")
        case "randread": return L("Random 4 KB reads")
        case "randwrite": return L("Random 4 KB writes")
        case "create": return L("Create small files")
        default: return L("Delete small files")
        }
    }

    var text: String {
        let n = value.formatted(.number.precision(.fractionLength(0)))
        switch key {
        case "seqwrite", "seqread": return L("\(n) MB/s")
        case "randread", "randwrite": return L("\(n) per second")
        default: return L("\(n) files per second")
        }
    }
}

struct SpeedTestError: Error { let message: String }

enum SpeedTest {
    private static func now() -> Double { Double(DispatchTime.now().uptimeNanoseconds) / 1e9 }
    private static let folderPrefix = ".ntfsrw-speedtest-"
    private static var interrupted = false         // the command line form: Control-C and the like
    private struct Interrupted: Error {}
    private static func carryOn() throws { if interrupted { throw Interrupted() } }

    /// Removes test folders that an earlier run left on the drive because it was
    /// cut short. One that belongs to a program that is still running is left alone.
    static func removeLeftovers(at mount: String) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: mount) else { return }
        for name in names where name.hasPrefix(folderPrefix) {
            let pid = pid_t(name.dropFirst(folderPrefix.count)) ?? 0
            if pid > 0, pid != getpid(), kill(pid, 0) == 0 || errno == EPERM { continue }
            try? FileManager.default.removeItem(atPath: mount + "/" + name)
        }
    }

    /// Runs the whole test. `progress` gets a line of text for each stage, `report` each result as it is known.
    static func run(at mount: String, progress: (String) -> Void, report: (SpeedRow) -> Void) throws {
        removeLeftovers(at: mount)
        let dir = mount + "/" + folderPrefix + "\(getpid())"
        guard mkdir(dir, 0o755) == 0 else {
            let why = String(cString: strerror(errno))
            throw SpeedTestError(message: L("The drive cannot be written to (\(why))."))
        }
        defer { try? FileManager.default.removeItem(atPath: dir) }

        let free = (try? URL(fileURLWithPath: mount).resourceValues(forKeys: [.volumeAvailableCapacityKey]))?
            .volumeAvailableCapacity ?? 0
        let chunk = 4 << 20
        var limit = min(Int64(8) << 30, Int64(free) / 4)
        limit -= limit % Int64(chunk)
        guard limit >= Int64(64 << 20) else {
            throw SpeedTestError(message: L("There is too little free space on the drive for a speed test."))
        }

        var raw: UnsafeMutableRawPointer?
        guard posix_memalign(&raw, 16384, chunk) == 0, let buf = raw else {
            throw SpeedTestError(message: L("Out of memory."))
        }
        defer { Foundation.free(buf) }
        // data that does not compress, so the drive cannot cheat
        var x: UInt64 = 0x9E3779B97F4A7C15 ^ UInt64(getpid())
        let words = buf.bindMemory(to: UInt64.self, capacity: chunk / 8)
        for i in 0..<(chunk / 8) {
            x ^= x << 13; x ^= x >> 7; x ^= x << 17
            words[i] = x
        }

        let path = dir + "/large.bin"
        let fd = open(path, O_CREAT | O_RDWR | O_TRUNC, 0o644)
        guard fd >= 0 else { throw SpeedTestError(message: L("Could not create the test file.")) }
        defer { close(fd) }
        _ = fcntl(fd, F_NOCACHE, 1)         // measure the drive, not the Mac's memory

        progress(L("Writing a large file…"))
        var written: Int64 = 0
        var t0 = now()
        while written < limit && now() - t0 < 6 {
            try carryOn()
            let n = write(fd, buf, chunk)
            guard n == chunk else {
                let why = String(cString: strerror(errno))
                throw SpeedTestError(message: L("Writing failed (\(why))."))
            }
            written += Int64(n)
        }
        fsync(fd)
        report(SpeedRow(key: "seqwrite", value: Double(written) / 1e6 / max(now() - t0, 1e-6)))

        progress(L("Reading it back…"))
        lseek(fd, 0, SEEK_SET)
        var got: Int64 = 0
        t0 = now()
        while got < written && now() - t0 < 6 {
            try carryOn()
            let n = read(fd, buf, chunk)
            guard n > 0 else { break }
            got += Int64(n)
        }
        report(SpeedRow(key: "seqread", value: Double(got) / 1e6 / max(now() - t0, 1e-6)))

        progress(L("Small random reads and writes…"))
        let blocks = written / 4096
        var ops = 0
        t0 = now()
        while now() - t0 < 2 {
            try carryOn()
            guard pread(fd, buf, 4096, Int64.random(in: 0..<blocks) * 4096) == 4096 else { break }
            ops += 1
        }
        report(SpeedRow(key: "randread", value: Double(ops) / max(now() - t0, 1e-6)))
        ops = 0
        t0 = now()
        while now() - t0 < 2 {
            try carryOn()
            guard pwrite(fd, buf, 4096, Int64.random(in: 0..<blocks) * 4096) == 4096 else { break }
            ops += 1
        }
        fsync(fd)
        report(SpeedRow(key: "randwrite", value: Double(ops) / max(now() - t0, 1e-6)))
        unlink(path)

        progress(L("Creating and deleting small files…"))
        var count = 0
        t0 = now()
        while count < 3000 && now() - t0 < 4 {
            if interrupted { break }
            let f = open("\(dir)/f\(count)", O_CREAT | O_WRONLY, 0o644)
            guard f >= 0 else { break }
            _ = write(f, buf, 4096)
            close(f)
            count += 1
        }
        report(SpeedRow(key: "create", value: Double(count) / max(now() - t0, 1e-6)))
        t0 = now()
        for i in 0..<count { unlink("\(dir)/f\(i)") }
        try carryOn()
        report(SpeedRow(key: "delete", value: Double(count) / max(now() - t0, 1e-6)))
    }

    /// `NTFSDrives --speedtest <mount point>`: results as key<TAB>value lines.
    static func commandLine(_ mount: String) -> Int32 {
        setvbuf(stdout, nil, _IOLBF, 0)
        // Interrupted (Control-C, the terminal closed): the test stops at its
        // next step and takes its files away, as it does when it ends by itself.
        var watchers: [DispatchSourceSignal] = []
        for sig in [SIGINT, SIGTERM, SIGHUP, SIGPIPE] {
            signal(sig, SIG_IGN)
            let w = DispatchSource.makeSignalSource(signal: sig, queue: .global())
            w.setEventHandler {
                interrupted = true
                DispatchQueue.global().asyncAfter(deadline: .now() + 10) { exit(130) }     // a write that never returns
            }
            w.resume()
            watchers.append(w)
        }
        defer { watchers.forEach { $0.cancel() } }
        do {
            try run(at: mount, progress: { _ in }, report: { print("\($0.key)\t\(Int($0.value.rounded()))") })
            return 0
        } catch let e as SpeedTestError {
            print("error\t\(e.message)")
        } catch is Interrupted {
            return 130
        } catch {
            print("error\t\(error.localizedDescription)")
        }
        return 1
    }
}
