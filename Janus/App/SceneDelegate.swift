import UIKit

final class SceneDelegate: UIResponder, UIWindowSceneDelegate {
    var window: UIWindow?
    private var engine: CaptureEngine?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid

    func scene(_ scene: UIScene, willConnectTo _: UISceneSession, options _: UIScene.ConnectionOptions) {
        guard let windowScene = scene as? UIWindowScene else { return }
        AppEnvironment.prepareForUITest()
        let queue = DispatchQueue(label: "ch.orellbuehler.janus.pipeline", qos: .userInteractive)
        let engine = CaptureEngine(
            source: AppEnvironment.makeSource(queue: queue),
            queue: queue,
            faceDetector: AppEnvironment.makeFaceDetector(),
            location: AppEnvironment.makeLocation()
        )
        self.engine = engine
        let window = UIWindow(windowScene: windowScene)
        window.overrideUserInterfaceStyle = .dark
        window.rootViewController = CaptureViewController(engine: engine)
        window.makeKeyAndVisible()
        self.window = window
    }

    func sceneWillResignActive(_: UIScene) {
        // Nothing can be rendered in the background: a photo that is not saved yet gets its fallback now.
        engine?.prepareToLeave()
    }

    func sceneDidEnterBackground(_: UIScene) {
        // Finishing the file and saving it to Photos must not be cut off by suspension.
        endBackgroundTask()
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "finish recording") { [weak self] in
            Task { @MainActor [weak self] in self?.endBackgroundTask() }
        }
        guard let engine else {
            endBackgroundTask()
            return
        }
        // Rendering is allowed until this returns, and the lock button leaves no time between the two calls.
        _ = engine.prepareToLeave().wait(timeout: .now() + 2)
        engine.suspend { [weak self] in
            Task { @MainActor [weak self] in self?.endBackgroundTask() }
        }
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    func sceneWillEnterForeground(_: UIScene) {
        engine?.resume()
    }
}
