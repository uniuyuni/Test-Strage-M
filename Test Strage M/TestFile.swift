//
//  TestFile.swift
//  Test Strage M
//
//  テストパターンと、キャッシュを通さないテストファイルの書き込み・検証
//

import Foundation

let CHUNK_SIZE = 8*1024*1024    // 1 回の read/write の大きさ (ページの倍数)

// SplitMix64 の列。i 番目の 8 バイトは seed と位置 i だけで決まるので、
// ファイル内でブロックが入れ替わっても検出できる。
enum TestPattern {
    static let gamma: UInt64 = 0x9E37_79B9_7F4A_7C15

    @inline(__always) static func word(seed: UInt64, index: Int) -> UInt64 {
        var z = seed &+ (UInt64(truncatingIfNeeded: index) &+ 1) &* gamma
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    // 実行ごとのシードとファイル番号から、そのファイルのシードを作る
    static func fileSeed(runSeed: UInt64, fileIndex: Int) -> UInt64 {
        return word(seed: runSeed, index: fileIndex)
    }
}

enum WriteResult {
    case written(seconds: Double)
    case diskFull
    case failed(String)
}

enum VerifyResult {
    case ok(seconds: Double)
    case mismatch(badBytes: Int, firstOffset: Int, seconds: Double)
    case sizeMismatch(actual: Int)
    case readError(String)
}

private func errnoText(_ what: String) -> String {
    let e = errno
    return "\(what): \(String(cString: strerror(e))) (errno \(e))"
}

// size バイトのテストパターンを書き、F_FULLFSYNC でドライブまで送る。
// 失敗したら途中まで書いたファイルを消す。
func writeTestFile(path: String, size: Int, seed: UInt64) -> WriteResult {
    let fd = open(path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
    if fd < 0 {
        return errno == ENOSPC ? .diskFull : .failed(errnoText("open"))
    }
    func fail(_ result: WriteResult) -> WriteResult {
        close(fd)
        if unlink(path) != 0, case .failed(let msg) = result {
            return .failed(msg + "; " + errnoText("unlink partial file"))
        }
        return result
    }
    if fcntl(fd, F_NOCACHE, 1) < 0 { return fail(.failed(errnoText("F_NOCACHE"))) }

    let buf = UnsafeMutableRawPointer.allocate(byteCount: CHUNK_SIZE, alignment: 4096)
    defer { buf.deallocate() }
    let words = buf.bindMemory(to: UInt64.self, capacity: CHUNK_SIZE/8)

    var seconds = 0.0
    var offset = 0
    while offset < size {
        let n = min(CHUNK_SIZE, size - offset)
        let base = offset/8
        for i in 0..<(n+7)/8 { words[i] = TestPattern.word(seed: seed, index: base+i) }

        let start = Date()
        var done = 0
        while done < n {
            let r = write(fd, buf + done, n - done)
            if r < 0 {
                if errno == EINTR { continue }
                return fail(errno == ENOSPC ? .diskFull : .failed(errnoText("write")))
            }
            done += r
        }
        seconds += Date().timeIntervalSince(start)
        offset += n
    }

    let start = Date()
    if fcntl(fd, F_FULLFSYNC) < 0 {
        // F_FULLFSYNC 非対応のファイルシステムでは fsync に落とす
        if (errno != ENOTSUP && errno != ENOTTY) || fsync(fd) < 0 {
            return fail(.failed(errnoText("sync")))
        }
    }
    if close(fd) < 0 {
        let result = WriteResult.failed(errnoText("close"))
        unlink(path)
        return result
    }
    seconds += Date().timeIntervalSince(start)
    return .written(seconds: seconds)
}

// キャッシュを通さず読み、長さと全ての 8 バイトを期待値と比べる
func verifyTestFile(path: String, expectedSize: Int, seed: UInt64) -> VerifyResult {
    let fd = open(path, O_RDONLY)
    if fd < 0 { return .readError(errnoText("open")) }
    defer { close(fd) }
    if fcntl(fd, F_NOCACHE, 1) < 0 { return .readError(errnoText("F_NOCACHE")) }

    var st = stat()
    if fstat(fd, &st) < 0 { return .readError(errnoText("fstat")) }
    if Int(st.st_size) != expectedSize { return .sizeMismatch(actual: Int(st.st_size)) }

    let buf = UnsafeMutableRawPointer.allocate(byteCount: CHUNK_SIZE, alignment: 4096)
    defer { buf.deallocate() }
    let words = buf.bindMemory(to: UInt64.self, capacity: CHUNK_SIZE/8)

    var seconds = 0.0
    var badBytes = 0
    var firstOffset = -1
    var offset = 0
    while offset < expectedSize {
        let n = min(CHUNK_SIZE, expectedSize - offset)
        let start = Date()
        var done = 0
        while done < n {
            let r = read(fd, buf + done, n - done)
            if r < 0 {
                if errno == EINTR { continue }
                return .readError(errnoText("read at offset \(offset + done)"))
            }
            if r == 0 { return .readError("unexpected end of file at offset \(offset + done)") }
            done += r
        }
        seconds += Date().timeIntervalSince(start)

        let base = offset/8
        for i in 0..<n/8 where words[i] != TestPattern.word(seed: seed, index: base+i) {
            badBytes += 8
            if firstOffset < 0 { firstOffset = offset + i*8 }
        }
        offset += n
    }
    if badBytes > 0 {
        return .mismatch(badBytes: badBytes, firstOffset: firstOffset, seconds: seconds)
    }
    return .ok(seconds: seconds)
}
