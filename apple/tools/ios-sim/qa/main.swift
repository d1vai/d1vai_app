import UIKit

final class Pad: UIViewController, UIScrollViewDelegate {
  let label = UILabel()
  let scroll = UIScrollView()
  var taps = 0, swipes = 0
  var ready = false
  var history = ""
  var dragOrigin: CGFloat?

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemTeal
    scroll.delegate = self
    scroll.contentInsetAdjustmentBehavior = .never
    scroll.decelerationRate = .fast
    scroll.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
    view.addSubview(scroll)
    for row in 0..<100 {
      let item = UILabel(frame: CGRect(x: 30, y: row * 64, width: 120, height: 64))
      item.text = "Row \(row)"
      scroll.addSubview(item)
    }
    view.addSubview(label)
    label.numberOfLines = 0
    label.font = .monospacedSystemFont(ofSize: 25, weight: .bold)
    label.textAlignment = .center
  }

  override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    scroll.frame = view.bounds
    scroll.contentSize = CGSize(width: view.bounds.width, height: 6400)
    label.frame = view.bounds
    report()
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    ready = true
    report()
  }

  func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
    dragOrigin = scrollView.contentOffset.y
  }

  func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
    guard let origin = dragOrigin else { return }
    dragOrigin = nil
    let distance = scrollView.contentOffset.y - origin
    history += " scroll(\(Int(distance)))"
    if distance > view.bounds.height * 0.25 { swipes += 1 }
    view.backgroundColor = .systemMint
    report()
  }

  @objc func tapped(_ sender: UITapGestureRecognizer) {
    let p = sender.location(in: view)
    history += " tap(\(Int(p.x)),\(Int(p.y)))"
    if abs(p.x - view.bounds.midX) < 4 && abs(p.y - view.bounds.midY) < 4 { taps += 1 }
    view.backgroundColor = .systemYellow
    report()
  }
  func report() {
    let s =
      "D1V QA\nTap \(taps)   Swipe \(swipes)\n\(Int(view.bounds.width)) x \(Int(view.bounds.height))"
    label.text = s
    guard ready else { return }
    try? ((CommandLine.arguments.last ?? "") + "\n" + s + "\n" + history).write(
      to: URL.documentsDirectory.appendingPathComponent("events.txt"), atomically: true,
      encoding: .utf8)
  }
}
class App: UIResponder, UIApplicationDelegate {
  func application(
    _ application: UIApplication, configurationForConnecting session: UISceneSession,
    options: UIScene.ConnectionOptions
  ) -> UISceneConfiguration {
    let config = UISceneConfiguration(name: nil, sessionRole: session.role)
    config.delegateClass = Scene.self
    return config
  }
}
class Scene: UIResponder, UIWindowSceneDelegate {
  var window: UIWindow?
  func scene(
    _ scene: UIScene, willConnectTo session: UISceneSession, options: UIScene.ConnectionOptions
  ) {
    window = UIWindow(windowScene: scene as! UIWindowScene)
    window!.rootViewController = Pad()
    window!.makeKeyAndVisible()
  }
}
UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil, NSStringFromClass(App.self))
