import AppKit

@MainActor
final class MenuDisplay {
    private weak var button: NSStatusBarButton?
    private var icon: NSImage?
    private var location: String?
    private var timer: Timer?
    private var previous: Traffic?
    private var speeds: [String] = []

    func configure(_ button: NSStatusBarButton, icon: String?, location: String?, speed: Bool) {
        self.button = button
        self.icon = icon.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil) }
        self.location = location
        if !speed {
            stop()
        } else if timer == nil {
            previous = Traffic.sample()
            speeds = ["—", "—"]
            let timer = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            timer.tolerance = 0.1
            RunLoop.main.add(timer, forMode: .common)
            self.timer = timer
        }
        render()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        previous = nil
        speeds = []
    }

    private func tick() {
        let sample = Traffic.sample()
        let next = sample?.rates(since: previous) ?? ["—", "—"]
        previous = sample
        guard speeds != next else { return }
        speeds = next
        render()
    }

    private func render() {
        guard let button else { return }
        let title = NSAttributedString(string: location ?? "", attributes: [.font: NSFont.menuBarFont(ofSize: 13)])
        let width = min(110, ceil(title.size().width))
        let titleX: CGFloat = icon == nil ? 0 : 22
        let speedX = titleX + (width > 0 ? width + 7 : 0)
        let size = NSSize(width: speeds.isEmpty ? (width > 0 ? titleX + width : 18) : speedX + 61, height: 22)
        let image = NSImage(size: size, flipped: false) { [icon, speeds] _ in
            if let icon {
                let scale = 18 / max(icon.size.width, icon.size.height)
                let w = icon.size.width * scale, h = icon.size.height * scale
                icon.draw(in: NSRect(x: (18-w)/2, y: (22-h)/2, width: w, height: h))
            }
            if width > 0 {
                title.draw(with: NSRect(x: titleX, y: floor((22-title.size().height)/2), width: width, height: title.size().height),
                           options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            }
            let font = NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .medium)
            for (index, value) in speeds.enumerated() {
                let y: CGFloat = index == 0 ? 10.5 : -0.5
                let attributes: [NSAttributedString.Key: Any] = [.font: font]
                let arrow = index == 0 ? "↑" : "↓"
                arrow.draw(at: CGPoint(x: speedX, y: y), withAttributes: attributes)
                let text = NSAttributedString(string: value, attributes: attributes)
                text.draw(at: CGPoint(x: speedX + 61 - ceil(text.size().width), y: y))
            }
            return true
        }
        image.isTemplate = true
        button.image = image
        let label = (["NetSwitch", location].compactMap { $0 } + zip(["↑ ", "↓ "], speeds).map(+)).joined(separator: " · ")
        button.toolTip = label
        button.setAccessibilityLabel(label)
    }
}
