// swift-tools-version:5.9
// SPDX-License-Identifier: GPL-3.0-or-later
import PackageDescription

let package = Package(
    name: "MT76",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MT76Kit", targets: ["MT76Kit"]),
        .executable(name: "mt76ctl", targets: ["mt76ctl"]),
        .executable(name: "MT76Bar", targets: ["MT76Bar"]),
    ],
    targets: [
        .target(name: "MT76Kit"),
        .executableTarget(name: "mt76ctl", dependencies: ["MT76Kit"]),
        .executableTarget(name: "MT76Bar", dependencies: ["MT76Kit"]),
    ]
)
