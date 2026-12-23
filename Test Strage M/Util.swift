//
//  Util.swift
//  Test Strage M
//
//  Created by うに on 2020/08/27.
//  Copyright © 2020 うに. All rights reserved.
//

import Foundation

func toStringCanmaFormat(_ v: Int) -> String {
    let formatter = NumberFormatter()
    formatter.numberStyle = NumberFormatter.Style.decimal
    formatter.groupingSeparator = ","
    formatter.groupingSize = 3
    
    return formatter.string(from: NSNumber(value: v)) ?? ""
}
