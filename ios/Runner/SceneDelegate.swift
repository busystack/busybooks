import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    Documents.shared.scene = scene as? UIWindowScene
    Documents.shared.accept(connectionOptions.urlContexts)
  }

  override func scene(_ scene: UIScene, openURLContexts contexts: Set<UIOpenURLContext>) {
    Documents.shared.accept(contexts)
  }

  override func sceneDidEnterBackground(_ scene: UIScene) {
    Documents.shared.suspend()
    super.sceneDidEnterBackground(scene)
  }
}
