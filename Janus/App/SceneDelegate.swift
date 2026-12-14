import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var engine: CaptureEngine?

    func scene(_ scene: UIScene, willConnectTo _: UISceneSession, options _: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        AppEnvironment.prepareForUITest()
        let queue = DispatchQueue(label: "ch.orellbuehler.janus.pipeline", qos: .userInteractive)
        let engine = CaptureEngine(source: AppEnvironment.makeSource(queue: queue), queue: queue)
        self.engine = engine
        let window = UIWindow(windowScene: windowScene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = CaptureViewController(engine: engine)
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneDidEnterBackground(_: UIScene) {
        engine?.suspend()
    }

    func sceneWillEnterForeground(_: UIScene) {
        engine?.resume()
    }
}
