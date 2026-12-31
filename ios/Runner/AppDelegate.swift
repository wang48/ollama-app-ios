import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    if #unavailable(iOS 13.0) {
      GeneratedPluginRegistrant.register(with: self)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}

// Flutter 3.29 looks up its plugin registry through the app delegate's window.
// With UIScene the storyboard creates that window only when the scene connects.
@available(iOS 13.0, *)
class SceneDelegate: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?

  func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions
  ) {
    guard let delegate = UIApplication.shared.delegate as? AppDelegate,
          let window = window,
          let controller = window.rootViewController as? FlutterViewController else { return }
    delegate.window = window
    GeneratedPluginRegistrant.register(with: controller)
  }

  func sceneDidDisconnect(_ scene: UIScene) {
    if let delegate = UIApplication.shared.delegate as? AppDelegate, delegate.window === window {
      delegate.window = nil
    }
  }
}
