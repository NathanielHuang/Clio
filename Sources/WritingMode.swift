import Foundation

enum EditorLayout: Int, Codable, Equatable {
    case source = 0
    case split = 1
    case preview = 2

    var title: String {
        switch self {
        case .source: return "源码"
        case .split: return "并排"
        case .preview: return "预览"
        }
    }
}

enum EditorPresentation: Equatable {
    case writing(returnTo: EditorLayout)
    case layout(EditorLayout)

    var layout: EditorLayout {
        switch self {
        case .writing: return .source
        case .layout(let value): return value
        }
    }

    var isWriting: Bool {
        if case .writing = self { return true }
        return false
    }

    var returnLayout: EditorLayout {
        switch self {
        case .writing(let back): return back
        case .layout(let value): return value
        }
    }

    var rightGroupSelection: Int? {
        switch self {
        case .writing: return nil
        case .layout(let value): return value.rawValue
        }
    }
}

enum WritingFeature {
    static var enabled: Bool {
        if ProcessInfo.processInfo.environment["CLIO_DISABLE_WRITING"] == "1" { return false }
        return !UserDefaults.standard.bool(forKey: "clioDisableWritingMode")
    }
}
