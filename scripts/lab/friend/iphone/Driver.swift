// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
import Foundation
import XCTest

#if canImport(UIKit)
  import UIKit
#endif

/// Written from the code that XCTest calls when one of its own steps fails.
nonisolated(unsafe) private var troubles: [String] = []

/// The finger and the eye on the simulated iPhone: one JSON line in, one JSON line out, on a port of this computer.
/// Everything that needs thought is in iphone.py.
@MainActor
final class Driver: XCTestCase {
  private static let home = "com.apple.springboard"
  private var apps: [String: XCUIApplication] = [:]

  nonisolated override func record(_ issue: XCTIssue) {
    troubles.append(issue.compactDescription)
  }

  func testDrive() throws {
    let port = ProcessInfo.processInfo.environment["DRIVER_PORT"].flatMap { UInt16($0) } ?? 29870
    let door = try Door(port: port)
    var driving = true
    while driving {
      guard let caller = door.caller() else {
        RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.005))
        continue
      }
      let ask = (try? JSONSerialization.jsonObject(with: caller.line())) as? [String: Any] ?? [:]
      troubles = []
      var told: [String: Any] = [:]
      do {
        told["value"] = try answer(ask)
      } catch {
        told["error"] = "\(error)"
      }
      told["troubles"] = troubles
      caller.tell((try? JSONSerialization.data(withJSONObject: told)) ?? Data("{\"error\":\"no JSON\"}".utf8))
      driving = ask["do"] as? String != "quit"
    }
  }

  private func answer(_ ask: [String: Any]) throws -> Any {
    let app = known(ask["app"] as? String ?? Driver.home)
    let hold = ask["hold"] as? Double ?? 0
    switch ask["do"] as? String {
    case "hello", "quit":
      return "\(XCUIDevice.shared.orientation.rawValue)"
    case "tree":
      var found: [[String: Any]] = []
      describe(try app.snapshot(), 0, &found)
      return found
    case "state":
      return Int(app.state.rawValue)
    case "tap":
      let spot = place(app, ask["x"], ask["y"])
      if hold > 0 { spot.press(forDuration: hold) } else { spot.tap() }
    case "drag":
      let speed = XCUIGestureVelocity(rawValue: CGFloat(ask["speed"] as? Double ?? 800))
      place(app, ask["x"], ask["y"]).press(
        forDuration: hold, thenDragTo: place(app, ask["x2"], ask["y2"]), withVelocity: speed, thenHoldForDuration: 0)
    case "type":
      app.typeText(ask["text"] as? String ?? "")
    case "picture":
      return XCUIScreen.main.screenshot().pngRepresentation.base64EncodedString()
    case "turn":
      XCUIDevice.shared.orientation = UIDeviceOrientation(rawValue: ask["to"] as? Int ?? 1) ?? .portrait
    case "home":
      XCUIDevice.shared.press(.home)
    case "lock":
      try press("pressLockButton")
    default:
      throw Refused(why: "do not know how to do \(ask)")
    }
    return true
  }

  private func known(_ name: String) -> XCUIApplication {
    let app = apps[name] ?? XCUIApplication(bundleIdentifier: name)
    apps[name] = app
    return app
  }

  private func place(_ app: XCUIApplication, _ x: Any?, _ y: Any?) -> XCUICoordinate {
    let corner = app.coordinate(withNormalizedOffset: CGVector(dx: 0, dy: 0))
    return corner.withOffset(CGVector(dx: x as? Double ?? 0, dy: y as? Double ?? 0))
  }

  /// The side button has no public name; without it the answer says so.
  private func press(_ button: String) throws {
    #if canImport(ObjectiveC)
      let name = NSSelectorFromString(button)
      if XCUIDevice.shared.responds(to: name) {
        _ = XCUIDevice.shared.perform(name)
        return
      }
    #endif
    throw Refused(why: "this Xcode has no \(button)")
  }

  private func describe(_ node: any XCUIElementSnapshot, _ depth: Int, _ found: inout [[String: Any]]) {
    let box = node.frame
    var item: [String: Any] = [
      "type": Int(node.elementType.rawValue), "label": node.label, "id": node.identifier, "title": node.title, "depth": depth,
      "x": number(box.origin.x), "y": number(box.origin.y), "w": number(box.size.width), "h": number(box.size.height),
      "enabled": node.isEnabled, "selected": node.isSelected,
    ]
    if let value = node.value { item["value"] = "\(value)" }
    if let hint = node.placeholderValue { item["hint"] = hint }
    #if canImport(ObjectiveC)
      let focus = "hasKeyboardFocus"
      if let object = node as? NSObject, object.responds(to: NSSelectorFromString(focus)) {
        item["focus"] = object.value(forKey: focus) as? Bool ?? false
      }
    #endif
    found.append(item)
    for child in node.children { describe(child, depth + 1, &found) }
  }

  /// JSON has no word for the endless frames that some elements have.
  private func number(_ value: CGFloat) -> Double {
    value.isFinite ? (Double(value) * 10).rounded() / 10 : -1
  }
}

struct Refused: Error { let why: String }

/// A port that only this computer can reach.
struct Door {
  private let handle: Int32

  init(port: UInt16) throws {
    signal(SIGPIPE, SIG_IGN)
    #if canImport(Glibc)
      handle = socket(AF_INET, Int32(SOCK_STREAM.rawValue), 0)
    #else
      handle = socket(AF_INET, SOCK_STREAM, 0)
    #endif
    var yes: Int32 = 1
    setsockopt(handle, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_port = port.bigEndian
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    let door = handle
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(door, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
    }
    guard bound == 0, listen(door, 4) == 0 else { throw Refused(why: "port \(port): \(String(cString: strerror(errno)))") }
  }

  /// Who is at the door, or nobody: the test must go on turning its run loop.
  func caller() -> Caller? {
    var asked = pollfd(fd: handle, events: Int16(POLLIN), revents: 0)
    guard poll(&asked, 1, 10) > 0 else { return nil }
    let caller = accept(handle, nil, nil)
    guard caller >= 0 else { return nil }
    var patience = timeval(tv_sec: 5, tv_usec: 0)
    setsockopt(caller, SOL_SOCKET, SO_RCVTIMEO, &patience, socklen_t(MemoryLayout<timeval>.size))
    return Caller(handle: caller)
  }
}

struct Caller {
  let handle: Int32

  func line() -> Data {
    var said = Data()
    var part = [UInt8](repeating: 0, count: 65536)
    while said.last != 10 {
      let count = recv(handle, &part, part.count, 0)
      guard count > 0 else { break }
      said.append(contentsOf: part[0..<count])
    }
    return said
  }

  func tell(_ answer: Data) {
    let all = [UInt8](answer) + [10]
    var sent = 0
    while sent < all.count {
      let count = all[sent...].withUnsafeBytes { send(handle, $0.baseAddress, $0.count, 0) }
      guard count > 0 else { break }
      sent += count
    }
    close(handle)
  }
}
