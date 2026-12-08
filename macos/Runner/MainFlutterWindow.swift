import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    LinkHandler.shared.attach(flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}

// Rooms' links (watcher://join/CODE, CFBundleURLTypes in Info.plist) go to Dart through
// "watcher/link", which checks the code and joins the room (room_link.dart). One that opened
// Watcher waits here until Dart asks for it ("waiting"). Untested: the Mac build isn't run yet.
final class LinkHandler: NSObject {
  static let shared = LinkHandler()
  private var channel: FlutterMethodChannel?
  private var waiting: String?
  private var asked = false

  func attach(_ messenger: FlutterBinaryMessenger) {
    let channel = FlutterMethodChannel(name: "watcher/link", binaryMessenger: messenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self, call.method == "waiting" else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.asked = true
      result(self.waiting)
      self.waiting = nil
    }
    self.channel = channel
    // Set as the window loads, before the system hands over a link Watcher was opened with.
    NSAppleEventManager.shared().setEventHandler(
      self, andSelector: #selector(heard(_:reply:)),
      forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
  }

  @objc private func heard(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
    guard let link = event.paramDescriptor(forKeyword: AEKeyword(keyDirectObject))?.stringValue,
      link.lowercased().hasPrefix("watcher:"), link.count <= 200
    else { return }
    if asked, let channel = channel {
      channel.invokeMethod("open", arguments: link)
    } else {
      waiting = link
    }
  }
}
