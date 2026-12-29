// Standalone IPA for a user-initiated end-to-end install test. No network or storage.
import UIKit

@main
class LaunchTest: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ app: UIApplication, didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey:Any]?) -> Bool {
        let screen = UIWindow(frame: UIScreen.main.bounds)
        let vc = UIViewController()
        vc.view.backgroundColor = UIColor(red:0.05,green:0.07,blue:0.12,alpha:1)
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 16
        stack.translatesAutoresizingMaskIntoConstraints = false
        vc.view.addSubview(stack)
        for (text,style) in [("Harness Test",UIFont.TextStyle.largeTitle),("Запуск успішний",.headline),("v" + (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "") + " · iOS " + UIDevice.current.systemVersion,.body)] {
            let label = UILabel()
            label.font = .preferredFont(forTextStyle:style)
            label.adjustsFontForContentSizeCategory = true
            label.numberOfLines = 0
            label.textAlignment = .center
            label.textColor = style == .headline ? .systemMint : .white
            label.text = text
            stack.addArrangedSubview(label)
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo:vc.view.safeAreaLayoutGuide.leadingAnchor,constant:20),
            stack.trailingAnchor.constraint(equalTo:vc.view.safeAreaLayoutGuide.trailingAnchor,constant:-20),
            stack.centerYAnchor.constraint(equalTo:vc.view.centerYAnchor)
        ])
        screen.rootViewController = vc
        window = screen
        screen.makeKeyAndVisible()
        return true
    }
}
