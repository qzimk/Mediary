import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController

    // 与 Windows runner 对齐（main.cpp 里是 1280x720），并把最小尺寸卡在
    // 瀑布流还能成立的下限：再窄侧栏 + 三列就开始互相挤压。
    let target = NSRect(x: 0, y: 0, width: 1280, height: 720)
    var frame = self.frame
    frame.size = target.size
    self.setFrame(frame, display: true)
    self.minSize = NSSize(width: 1024, height: 640)
    self.center()

    // 界面是纯深色（见 docs/设计系统.md 的色板），标题栏跟着走暗色，
    // 否则窗口顶部一条亮白和内容格格不入。
    self.appearance = NSAppearance(named: .darkAqua)
    self.title = "mediary"

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}