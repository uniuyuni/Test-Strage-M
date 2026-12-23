// TestFile.swift の書き込み・検証を一時フォルダで確かめる (run_tests.sh から実行)
import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print((ok ? "ok   " : "FAIL ") + what)
    if !ok { failures += 1 }
}

let dir = NSTemporaryDirectory() + "tsm-test-\(getpid())"
try! FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(atPath: dir) }
let path = dir + "/00000000.tsm"
let size = CHUNK_SIZE + 4096 * 3   // チャンク境界をまたぐ
let seed = TestPattern.fileSeed(runSeed: 12345, fileIndex: 0)

if case .written = writeTestFile(path: path, size: size, seed: seed) { check(true, "write") } else { check(false, "write") }
if case .ok = verifyTestFile(path: path, expectedSize: size, seed: seed) { check(true, "verify intact") } else { check(false, "verify intact") }
if case .failed = writeTestFile(path: path, size: 4096, seed: seed) { check(true, "existing file is not overwritten") } else { check(false, "existing file is not overwritten") }
if case .mismatch = verifyTestFile(path: path, expectedSize: size, seed: seed &+ 1) { check(true, "other seed is detected") } else { check(false, "other seed is detected") }

// 2 つのブロックを入れ替える (同じファイル内のアドレス化け)
let h = FileHandle(forUpdatingAtPath: path)!
h.seek(toFileOffset: 0); let a = h.readData(ofLength: 4096)
h.seek(toFileOffset: UInt64(CHUNK_SIZE)); let b = h.readData(ofLength: 4096)
h.seek(toFileOffset: 0); h.write(b)
h.seek(toFileOffset: UInt64(CHUNK_SIZE)); h.write(a)
h.closeFile()
if case .mismatch(let bad, let first, _) = verifyTestFile(path: path, expectedSize: size, seed: seed) {
    check(bad == 8192 && first == 0, "swapped blocks: \(bad) bytes, first at \(first)")
} else { check(false, "swapped blocks") }

truncate(path, off_t(size - 4096))
if case .sizeMismatch(let actual) = verifyTestFile(path: path, expectedSize: size, seed: seed) {
    check(actual == size - 4096, "truncated file")
} else { check(false, "truncated file") }
if case .readError = verifyTestFile(path: dir + "/missing.tsm", expectedSize: size, seed: seed) { check(true, "missing file") } else { check(false, "missing file") }

exit(failures == 0 ? 0 : 1)
