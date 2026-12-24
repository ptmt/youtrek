import AppKit

/// A display-only sibling of the checkbox controls. No attachment characters enter the document.
final class TodoIssuePreview: NSView {
    static let rowHeight: CGFloat = 24
    let reference: TodoIssueReference
    let issue: IssuePreview
    enum Prefix { case none, account, issueID }
    let prefix: Prefix
    private let title: NSTextField
    private let badge: NSTextField
    private let tint: NSColor
    private let badgeWidth: CGFloat
    private let titleWidth: CGFloat
    var relativeFrame = NSRect.zero

    init(issue: IssuePreview, prefix: Prefix, account: TodoAccount, qualify: Bool) {
        reference = TodoIssueReference(accountID: account.id, id: issue.readableID)
        let name = qualify ? "\(account.alias):\(issue.readableID)" : issue.readableID
        self.issue = issue
        self.prefix = prefix
        let status = issue.status
        let category = IssueStatus.from(apiName: status)
        switch category {
        case .blocked: tint = .systemRed
        case .inProgress: tint = .systemBlue
        case .inReview: tint = .systemPurple
        default: tint = category.isClosed ? .systemGreen : .secondaryLabelColor
        }
        let text = issue.title.components(separatedBy: .newlines).joined(separator: " ")
        let label = switch prefix {
        case .none: text
        case .account: "\(account.alias) · \(text)"
        case .issueID: "\(name)  \(text)"
        }
        title = NSTextField(labelWithString: label)
        title.font = .systemFont(ofSize: 13)
        title.textColor = .secondaryLabelColor
        title.lineBreakMode = .byTruncatingTail
        titleWidth = ceil(title.intrinsicContentSize.width) + 6
        badge = NSTextField(labelWithString: status)
        badge.font = .systemFont(ofSize: 11, weight: .medium)
        badge.alignment = .center
        badge.lineBreakMode = .byTruncatingTail
        badgeWidth = ceil(badge.intrinsicContentSize.width) + 12
        super.init(frame: .zero)
        addSubview(title)
        addSubview(badge)
        toolTip = "\(name) · \(status)\n\(issue.title)"
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(name), \(issue.title), \(status)")
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    var preferredWidth: CGFloat { max(titleWidth + 8 + badgeWidth, ceil(badgeWidth / 0.48)) }

    private var badgeRect: NSRect {
        let width = min(badgeWidth, floor(bounds.width * 0.48))
        return NSRect(x: bounds.maxX - width, y: bounds.midY - 9, width: width, height: 18)
    }

    override func layout() {
        super.layout()
        let pill = badgeRect
        title.frame = NSRect(x: 0, y: bounds.midY - 8, width: max(0, pill.minX - 8), height: 16)
        badge.frame = pill.insetBy(dx: 4, dy: 2)
    }

    override func draw(_ dirtyRect: NSRect) {
        tint.withAlphaComponent(0.14).setFill()
        NSBezierPath(roundedRect: badgeRect, xRadius: 6, yRadius: 6).fill()
    }
}
