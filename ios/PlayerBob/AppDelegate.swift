import UIKit
import AVFoundation

// PLAYER BOB no iPhone: abre a mesma tela do app (a versão iPhone) dentro do app,
// com o som do iPhone em modo "player de música" (continua tocando com a tela bloqueada).
@main
final class AppDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        prepararSom()
        application.beginReceivingRemoteControlEvents()
        let w = UIWindow(frame: UIScreen.main.bounds)
        w.backgroundColor = .black
        w.rootViewController = PlayerViewController()
        w.makeKeyAndVisible()
        window = w
        return true
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        (window?.rootViewController as? PlayerViewController)?.voltou()
    }

    private func prepararSom() {
        let s = AVAudioSession.sharedInstance()
        try? s.setCategory(.playback, mode: .default, options: [])
        try? s.setActive(true)
    }
}
