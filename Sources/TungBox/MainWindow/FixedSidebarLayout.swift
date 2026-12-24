import AppKit

enum ConsoleLayout {
    static let defaultContentSize = NSSize(width: 1080, height: 700)
    static let sidebarWidth: CGFloat = 156
}

/// Navigation is always visible. Avoid split-view collapse and restoration state.
final class FixedSidebarLayout: NSView {
    let sidebar = NSView()
    let mainContent = PageViewport()

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        for view in [sidebar, mainContent] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            sidebar.leadingAnchor.constraint(equalTo: leadingAnchor),
            sidebar.topAnchor.constraint(equalTo: topAnchor),
            sidebar.bottomAnchor.constraint(equalTo: bottomAnchor),
            sidebar.widthAnchor.constraint(equalToConstant: ConsoleLayout.sidebarWidth),
            mainContent.leadingAnchor.constraint(equalTo: sidebar.trailingAnchor, constant: 1),
            mainContent.trailingAnchor.constraint(equalTo: trailingAnchor),
            mainContent.topAnchor.constraint(equalTo: topAnchor),
            mainContent.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    /// Keep page fitting sizes from becoming window minimum-size constraints.
    /// AppKit's tab view otherwise expands the window when selecting a wide page.
    func installPages(_ pages: NSTabView) {
        mainContent.install(pages)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// A frame-managed boundary: descendant Auto Layout cannot resize the window.
final class PageViewport: NSView {
    private var contentWidth: NSLayoutConstraint?
    private var contentHeight: NSLayoutConstraint?

    func install(_ content: NSView) {
        if let contentWidth, let contentHeight {
            NSLayoutConstraint.deactivate([contentWidth, contentHeight])
        }
        subviews.forEach { $0.removeFromSuperview() }
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        // Deferred pages can be mounted before AppKit sizes their viewport.
        let size = bounds.isEmpty
            ? NSSize(width: ConsoleLayout.defaultContentSize.width - ConsoleLayout.sidebarWidth - 1,
                     height: ConsoleLayout.defaultContentSize.height)
            : bounds.size
        let widthConstraint = content.widthAnchor.constraint(equalToConstant: size.width)
        let heightConstraint = content.heightAnchor.constraint(equalToConstant: size.height)
        contentWidth = widthConstraint
        contentHeight = heightConstraint
        NSLayoutConstraint.activate([widthConstraint, heightConstraint])
        needsLayout = true
    }

    override func layout() {
        guard !bounds.isEmpty else {
            super.layout()
            return
        }
        contentWidth?.constant = bounds.width
        contentHeight?.constant = bounds.height
        super.layout()
        for view in subviews {
            view.frame = bounds
        }
    }
}

final class ConsoleTabView: NSTabView {
    override func addTabViewItem(_ tabViewItem: NSTabViewItem) {
        if !(tabViewItem.view is PageViewport) {
            let viewport = PageViewport()
            if let page = tabViewItem.view {
                viewport.install(page)
            }
            tabViewItem.view = viewport
        }
        super.addTabViewItem(tabViewItem)
    }

    /// Creates a tab backed by an empty `PageViewport` placeholder so AppKit's
    /// default `NSTabViewItem` `NSView` is not eagerly wrapped before lazy load.
    func addDeferredTabViewItem(identifier: Any, label: String) {
        let item = NSTabViewItem(identifier: identifier)
        item.label = label
        item.view = PageViewport()
        super.addTabViewItem(item)
    }

    func installPage(_ page: NSView, at index: Int) {
        guard index >= 0, index < numberOfTabViewItems else { return }
        let item = tabViewItem(at: index)
        if let viewport = item.view as? PageViewport {
            viewport.install(page)
        } else {
            let viewport = PageViewport()
            viewport.install(page)
            item.view = viewport
        }
    }

    func hasInstalledPage(at index: Int) -> Bool {
        guard index >= 0, index < numberOfTabViewItems else { return false }
        return (tabViewItem(at: index).view as? PageViewport)?.subviews.isEmpty == false
    }
}
