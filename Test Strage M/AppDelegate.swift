//
//  AppDelegate.swift
//  Test Strage M
//
//  Created by うに on 2020/08/25.
//  Copyright © 2020 うに. All rights reserved.
//

import Cocoa

@main
class AppDelegate: NSObject, NSApplicationDelegate {

    // テスト中なら止めて後片付け (削除) が終わってから終了する
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let vc = ViewController.current, vc.isRunning else { return .terminateNow }
        vc.stopAndTerminateWhenDone()
        return .terminateLater
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return true
    }
}
