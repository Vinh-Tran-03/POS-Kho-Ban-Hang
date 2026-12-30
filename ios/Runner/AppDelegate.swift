import AudioToolbox
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    // Native iOS "tít" beep channel matching Android MainActivity.kt
    let beepChannel = FlutterMethodChannel(
      name: "com.posandroid.pos_flutter/beep",
      binaryMessenger: engineBridge.applicationRegistrar.messenger()
    )
    beepChannel.setMethodCallHandler { (call: FlutterMethodCall, result: @escaping FlutterResult) in
      if call.method == "beep" {
        AudioServicesPlaySystemSound(1057)
        result(true)
      } else {
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
