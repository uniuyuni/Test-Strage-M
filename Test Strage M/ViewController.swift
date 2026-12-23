//
//  ViewController.swift
//  Test Strage M
//
//  Created by うに on 2020/08/25.
//  Copyright © 2020 うに. All rights reserved.
//

import Cocoa

let MAX_FILE_SIZE: Int = 128*1024*1024     // 作成ファイルの最大サイズ
let FREE_MARGIN: UInt64 = 1024*1024         // ファイルシステム用に残す空き
let INFO_FILE = "TestStrageM-info.json"     // 「Verify Only」用にシードとサイズを残す

// マウントされているボリュームの情報
final class Volume {
    let url: URL
    let dispString: String
    let blockSize: UInt64
    private let fsid: fsid_t

    init?(url: URL, dispString: String) {
        var fs = statfs()
        guard statfs(url.path, &fs) == 0 else { return nil }
        self.url = url
        self.dispString = dispString
        self.blockSize = UInt64(fs.f_bsize)
        self.fsid = fs.f_fsid
    }

    // 同じボリュームが同じ場所にまだマウントされていれば使える空きバイト数、違えば nil
    func availableBytes() -> UInt64? {
        var fs = statfs()
        guard statfs(url.path, &fs) == 0,
              fs.f_fsid.val.0 == fsid.val.0, fs.f_fsid.val.1 == fsid.val.1 else { return nil }
        let mountPoint = withUnsafeBytes(of: fs.f_mntonname) { String(cString: $0.bindMemory(to: CChar.self).baseAddress!) }
        guard mountPoint == url.path else { return nil }
        return UInt64(fs.f_bavail) * UInt64(fs.f_bsize)
    }

    func path(_ name: String) -> String {
        return url.appendingPathComponent(name).path
    }
}

struct TestInfo: Codable {
    var seed: String    // UInt64 を 16 進で
    var sizes: [Int]
}

// テスト結果の集計
struct Summary {
    var available: UInt64 = 0
    var written = 0, writeSeconds = 0.0, writeErrors = 0, lowCoverage = false
    var verified = 0, readSeconds = 0.0, badBytes = 0, readErrors = 0
    var interrupted = false

    var failed: Bool { return writeErrors > 0 || lowCoverage || badBytes > 0 || readErrors > 0 }
}

// 別スレッドから読み書きする中断フラグ
final class StopFlag {
    private let lock = NSLock()
    private var flag = false
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return flag }
        set { lock.lock(); flag = newValue; lock.unlock() }
    }
}

class ViewController: NSViewController {

    @IBOutlet weak var volumeList: NSPopUpButton!
    @IBOutlet weak var refreshButton: NSButton!
    @IBOutlet weak var actionButton: NSButton!
    @IBOutlet weak var indicator: NSLevelIndicator!
    @IBOutlet weak var logView: NSTextView!
    @IBOutlet weak var dontDeleteFilesCheck: NSButton!
    @IBOutlet weak var deleteButton: NSButton!
    @IBOutlet weak var stateText: NSTextField!
    @IBOutlet weak var verifyButton: NSButton!

    static weak var current: ViewController?

    var logText: String = ""        // ログテキスト
    var volumeArray: [Volume] = []  // ストレージの情報配列
    let stop = StopFlag()           // 中断フラグ
    private(set) var isRunning = false
    private var runningVolume: Volume?
    private var needsRefresh = false
    private var terminateWhenDone = false
    private let workQueue = DispatchQueue(label: "test")

    override func viewDidLoad() {
        super.viewDidLoad()
        ViewController.current = self
        indicator.maxValue = 1000
        refreshVolumeList()

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(volumesChanged(_:)), name: NSWorkspace.didMountNotification, object: nil)
        center.addObserver(self, selector: #selector(volumesChanged(_:)), name: NSWorkspace.didUnmountNotification, object: nil)
    }

    @objc func volumesChanged(_ note: Notification) {
        guard isRunning else { refreshVolumeList(); return }
        needsRefresh = true
        if note.name == NSWorkspace.didUnmountNotification,
           let url = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
           url.standardizedFileURL.path == runningVolume?.url.standardizedFileURL.path {
            stop.value = true
            addLog("volume was unmounted!")
        }
    }

    @IBAction func onRefresh(_ sender: Any) {
        refreshVolumeList()
    }

    // 終了要求: 実行中なら止めて後片付けが終わってから終了する
    func stopAndTerminateWhenDone() {
        terminateWhenDone = true
        stop.value = true
        addLog("stop testing before quit...")
    }

    private func selectedVolume() -> Volume? {
        let index = volumeList.indexOfSelectedItem
        return volumeArray.indices.contains(index) ? volumeArray[index] : nil
    }

    private func confirm(_ message: String, _ info: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = info
        alert.addButton(withTitle: "OK")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    @IBAction func onButtonAction(_ sender: Any) {
        if isRunning {  // 中断
            stop.value = true
            actionButton.isEnabled = false
            addLog("stop testing...")
            return
        }
        guard let volume = selectedVolume() else { return }
        let keepFiles = dontDeleteFilesCheck.state == .on
        let existing = testFileNames(volume)
        if existing.count > 0 && !confirm("Delete existing test files?",
                                           "\(existing.count) test file(s) on \(volume.url.path) will be deleted before testing.") {
            return
        }

        run(volume, verifyOnly: false) {
            guard self.deleteTestFiles(volume) else {
                self.addLog("can't delete existing test files. test aborted.")
                self.finishState("RESULT: FAIL (can't delete existing test files)")
                return
            }
            var s = Summary()
            let runSeed = UInt64.random(in: UInt64.min...UInt64.max)
            let sizes = self.writeAll(volume, runSeed: runSeed, &s)
            self.saveInfo(volume, TestInfo(seed: String(runSeed, radix: 16), sizes: sizes))
            if !self.stop.value {
                self.verifyAll(volume, runSeed: runSeed, sizes: sizes, phase: (0.5, 0.5), &s)
            }
            s.interrupted = self.stop.value
            self.report(s)

            if keepFiles {
                self.addLog("test files are kept.")
            } else if s.failed {
                self.addLog("test files are kept for inspection. use \"Delete\" to remove them.")
            } else {
                _ = self.deleteTestFiles(volume)
            }
        }
    }

    @IBAction func onDeleteFiles(_ sender: Any) {
        guard let volume = selectedVolume() else { return }
        let names = testFileNames(volume)
        guard names.count > 0 else { addLog("no test files on \(volume.url.path)"); return }
        guard confirm("Delete test files?", "\(names.count) test file(s) on \(volume.url.path) will be deleted.") else { return }
        run(volume, verifyOnly: false) {
            _ = self.deleteTestFiles(volume)
        }
        actionButton.isEnabled = false  // 削除は途中で止めない
    }

    @IBAction func onVerifyFiles(_ sender: Any) {
        guard let volume = selectedVolume() else { return }
        run(volume, verifyOnly: true) {
            guard let info = self.loadInfo(volume), let runSeed = UInt64(info.seed, radix: 16) else {
                self.finishState("RESULT: NO DATA (no readable \(INFO_FILE))")
                return
            }
            var s = Summary()
            self.verifyAll(volume, runSeed: runSeed, sizes: info.sizes, phase: (0, 1), &s)
            s.interrupted = self.stop.value
            self.report(s)
        }
    }

    // 画面を実行中にし、body を作業スレッドで動かし、終わったら画面を戻す
    private func run(_ volume: Volume, verifyOnly: Bool, _ body: @escaping () -> Void) {
        isRunning = true
        runningVolume = volume
        stop.value = false
        ProcessInfo.processInfo.disableSuddenTermination()
        ProcessInfo.processInfo.disableAutomaticTermination("testing storage")
        volumeList.isEnabled = false
        actionButton.title = "Stop"
        deleteButton.isEnabled = false
        verifyButton.isEnabled = false
        refreshButton.isEnabled = false
        indicator.doubleValue = 0

        workQueue.async {
            body()
            self.addLog("finished!!")
            self.addLog("")
            DispatchQueue.main.async {
                self.isRunning = false
                self.runningVolume = nil
                ProcessInfo.processInfo.enableSuddenTermination()
                ProcessInfo.processInfo.enableAutomaticTermination("testing storage")
                self.volumeList.isEnabled = true
                self.actionButton.isEnabled = true
                self.actionButton.title = "Start"
                self.refreshButton.isEnabled = true
                if self.needsRefresh {
                    self.needsRefresh = false
                    self.refreshVolumeList()
                } else {
                    self.deleteButton.isEnabled = true
                    self.verifyButton.isEnabled = true
                }
                if self.terminateWhenDone {
                    NSApp.reply(toApplicationShouldTerminate: true)
                }
            }
        }
    }

    // MARK: - 画面更新 (どのスレッドからでも呼べる)

    func setStateText(_ text: String) {
        DispatchQueue.main.async { self.stateText.stringValue = text }
    }

    func finishState(_ text: String) {
        addLog(text)
        setStateText(text)
    }

    func setProgress(_ phase: (start: Double, span: Double), _ fraction: Double) {
        DispatchQueue.main.async {
            self.indicator.doubleValue = (phase.start + phase.span * min(max(fraction, 0), 1)) * self.indicator.maxValue
        }
    }

    func addLog(_ text: String) {
        DispatchQueue.main.async {
            self.logText += text + "\n"
            self.logView.string = self.logText
        }
    }

    // マウントボリュームのリストを作り直す
    func refreshVolumeList() {
        addLog("search mounted volumes...")

        let keys: [URLResourceKey] = [.volumeAvailableCapacityKey, .volumeTotalCapacityKey, .volumeNameKey, .volumeLocalizedFormatDescriptionKey]
        volumeArray.removeAll()
        if let urls = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: []) {
            let byteFormatter = ByteCountFormatter()
            byteFormatter.countStyle = .file
            for url in urls where url.path.hasPrefix("/Volumes/") {
                guard let values = try? url.resourceValues(forKeys: Set(keys)),
                      let total = values.volumeTotalCapacity, total > 0,
                      let available = values.volumeAvailableCapacity else { continue }
                let name = values.volumeName ?? "(no name)"
                let format = values.volumeLocalizedFormatDescription ?? "(unknown format)"
                let disp = name + " : " + format + ", "
                    + byteFormatter.string(fromByteCount: Int64(available)) + " / " + byteFormatter.string(fromByteCount: Int64(total))
                if let volume = Volume(url: url, dispString: disp) {
                    volumeArray.append(volume)
                    addLog(disp)
                } else {
                    addLog("can't stat \(url.path): \(String(cString: strerror(errno)))")
                }
            }
        } else {
            addLog("can't get mounted volumes")
        }

        // 選択肢の再構成
        volumeList.removeAllItems()
        for volume in volumeArray {
            volumeList.addItem(withTitle: volume.dispString)
        }

        // 開始可能か？
        let isAction = volumeArray.count > 0
        actionButton.isEnabled = isAction
        deleteButton.isEnabled = isAction
        verifyButton.isEnabled = isAction
    }

    // MARK: - テスト本体 (作業スレッド)

    func makeFilenameFromCount(_ count: Int) -> String {
        return String(format: "%08d", count) + ".tsm"
    }

    // ボリューム直下のテストファイル (00000000.tsm 形式と情報ファイル)
    func testFileNames(_ volume: Volume) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: volume.url.path)) ?? []
        return names.filter { name in
            name == INFO_FILE || (name.count == 12 && name.hasSuffix(".tsm") && name.prefix(8).allSatisfy { $0.isASCII && $0.isNumber })
        }.sorted()
    }

    func deleteTestFiles(_ volume: Volume) -> Bool {
        let names = testFileNames(volume)
        guard names.count > 0 else { return true }
        addLog("delete files...")
        var failures = 0
        for name in names {
            do {
                try FileManager.default.removeItem(atPath: volume.path(name))
            } catch {
                failures += 1
                addLog("can't delete file: \(name): \(error.localizedDescription)")
            }
        }
        addLog("deleted \(names.count - failures) file(s)" + (failures > 0 ? ", failed \(failures)" : ""))
        return failures == 0
    }

    func saveInfo(_ volume: Volume, _ info: TestInfo) {
        do {
            try JSONEncoder().encode(info).write(to: volume.url.appendingPathComponent(INFO_FILE))
        } catch {
            addLog("can't save \(INFO_FILE) (\"Verify Only\" will not work): \(error.localizedDescription)")
        }
    }

    func loadInfo(_ volume: Volume) -> TestInfo? {
        do {
            let data = try Data(contentsOf: volume.url.appendingPathComponent(INFO_FILE))
            return try JSONDecoder().decode(TestInfo.self, from: data)
        } catch {
            addLog("can't read \(INFO_FILE): \(error.localizedDescription)")
            return nil
        }
    }

    // 空きがなくなるまで書く。書けたファイルのサイズを返す
    func writeAll(_ volume: Volume, runSeed: UInt64, _ s: inout Summary) -> [Int] {
        addLog("write files...")
        guard let initial = volume.availableBytes() else {
            s.writeErrors += 1
            addLog("volume is not mounted any more: \(volume.url.path)")
            return []
        }
        s.available = initial

        var sizes: [Int] = []
        while !stop.value {
            guard let available = volume.availableBytes() else {
                s.writeErrors += 1
                addLog("volume is not mounted any more: \(volume.url.path)")
                break
            }
            let usable = available > FREE_MARGIN ? (available - FREE_MARGIN) / volume.blockSize * volume.blockSize : 0
            let size = Int(min(UInt64(MAX_FILE_SIZE), usable))
            if size <= 0 { break }

            let name = makeFilenameFromCount(sizes.count)
            let seed = TestPattern.fileSeed(runSeed: runSeed, fileIndex: sizes.count)
            switch autoreleasepool(invoking: { writeTestFile(path: volume.path(name), size: size, seed: seed) }) {
            case .written(let seconds):
                sizes.append(size)
                s.written += size
                s.writeSeconds += seconds
                setStateText("write bytes: \(toStringCanmaFormat(s.written)) Byte, \(speed(size, seconds)) MB/s")
                setProgress((0, 0.5), Double(s.written) / Double(initial))
                continue
            case .diskFull:
                addLog("disk full at \(name)")
            case .failed(let message):
                s.writeErrors += 1
                addLog("write file error! \(name): \(message)")
            }
            break
        }

        let threshold = 2 * FREE_MARGIN
        s.lowCoverage = !stop.value && s.writeErrors == 0 && initial > threshold && Double(s.written) < Double(initial) * 0.98
        addLog("total write size: \(toStringCanmaFormat(s.written)) Byte (available was \(toStringCanmaFormat(Int(initial))) Byte)")
        addLog("write speed: \(speed(s.written, s.writeSeconds)) MB/s")
        return sizes
    }

    func verifyAll(_ volume: Volume, runSeed: UInt64, sizes: [Int], phase: (Double, Double), _ s: inout Summary) {
        addLog("verify files...")
        let total = max(sizes.reduce(0, +), 1)
        var done = 0
        for (i, size) in sizes.enumerated() {
            if stop.value { break }
            guard volume.availableBytes() != nil else {
                s.readErrors += sizes.count - i
                addLog("volume is not mounted any more: \(volume.url.path)")
                break
            }
            let name = makeFilenameFromCount(i)
            let seed = TestPattern.fileSeed(runSeed: runSeed, fileIndex: i)
            switch autoreleasepool(invoking: { verifyTestFile(path: volume.path(name), expectedSize: size, seed: seed) }) {
            case .ok(let seconds):
                s.verified += size
                s.readSeconds += seconds
                setStateText("verify success bytes: \(toStringCanmaFormat(s.verified)) Byte, \(speed(size, seconds)) MB/s")
            case .mismatch(let badBytes, let firstOffset, let seconds):
                s.verified += size - badBytes
                s.badBytes += badBytes
                s.readSeconds += seconds
                addLog("verify file error! \(name): \(toStringCanmaFormat(badBytes)) Byte differ, first at offset \(toStringCanmaFormat(firstOffset))")
                setStateText("verify failure bytes: \(toStringCanmaFormat(s.badBytes)) Byte")
            case .sizeMismatch(let actual):
                s.readErrors += 1
                addLog("verify file error! \(name): size is \(toStringCanmaFormat(actual)) Byte, expected \(toStringCanmaFormat(size))")
            case .readError(let message):
                s.readErrors += 1
                addLog("read file error! \(name): \(message)")
            }
            done += size
            setProgress(phase, Double(done) / Double(total))
        }
        addLog("total verify success size: \(toStringCanmaFormat(s.verified)) Byte")
        addLog("total verify failure size: \(toStringCanmaFormat(s.badBytes)) Byte")
        addLog("read errors: \(s.readErrors) file(s)")
        addLog("read speed: \(speed(s.verified + s.badBytes, s.readSeconds)) MB/s")
    }

    func report(_ s: Summary) {
        if s.writeErrors > 0 { addLog("write errors: \(s.writeErrors)") }
        if s.lowCoverage { addLog("written size is less than 98% of the available space.") }
        if s.failed {
            finishState("RESULT: FAIL")
        } else if s.interrupted {
            finishState("RESULT: INTERRUPTED (incomplete)")
        } else {
            finishState("RESULT: PASS")
        }
    }

    private func speed(_ bytes: Int, _ seconds: Double) -> Double {
        return seconds > 0 ? round(Double(bytes) / seconds / 1e5) / 10 : 0
    }
}
