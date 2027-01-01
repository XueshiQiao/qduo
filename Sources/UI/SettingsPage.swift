import SwiftUI

/// The settings window's sidebar: a fixed list of pages.
///
/// This replaces the plug-in tool registry the code was extracted from. That
/// registry existed so a multi-tool app could grow tabs without the shell knowing
/// about them; this app is one tool, so the indirection bought nothing and the
/// pages are simply named here. Order in `allCases` is order in the sidebar, and
/// `Block` decides where the separators fall.
enum SettingsPage: String, CaseIterable, Hashable, Identifiable {
    case general
    case actions
    case suggest
    case plugins
    case ocr
    case history
    case models
    case speech
    case aiSetup
    /// After what everybody uses: it is for the few whose apps need it.
    case advanced
    case moreApps
    case about

    var id: String { rawValue }

    /// Which sidebar block the row sits in. Blocks are separated by a gap with no
    /// header, the way System Settings separates its groups.
    ///
    /// `info` holds what is not a feature of this app: the author's other apps,
    /// and About. Cross-promotion stays out of the feature list.
    enum Block: Int, CaseIterable { case popup, history, app, info }

    var block: Block {
        switch self {
        case .general, .actions, .suggest, .plugins, .ocr: return .popup
        case .history:                              return .history
        case .models, .speech, .aiSetup, .advanced: return .app
        case .moreApps, .about:                     return .info
        }
    }

    var title: String {
        switch self {
        case .general:    return L("page.general")
        case .actions:    return L("page.actions")
        case .suggest:    return L("page.suggest")
        case .plugins:    return L("page.plugins")
        case .history:    return L("page.history")
        case .advanced:   return L("page.advanced")
        case .ocr:        return L("page.ocr")
        case .models:     return L("page.models")
        case .speech:     return L("page.speech")
        case .aiSetup:    return L("page.aiSetup")
        case .moreApps:   return L("page.moreApps")
        case .about:      return L("page.about")
        }
    }

    var symbol: String {
        switch self {
        case .general:    return "gearshape.fill"
        case .actions:    return "list.bullet.rectangle.fill"
        case .suggest:    return "lightbulb.fill"
        case .plugins:    return "puzzlepiece.extension.fill"
        case .history:    return "clock.arrow.circlepath"
        case .advanced:   return "slider.horizontal.3"
        case .ocr:        return "viewfinder"
        case .models:     return "brain.head.profile"
        case .speech:     return "speaker.wave.2.fill"
        case .aiSetup:    return "sparkles"
        case .moreApps:   return "square.grid.2x2.fill"
        case .about:      return "info.circle.fill"
        }
    }

    var color: Color {
        switch self {
        case .general:    return Color(nsColor: .systemGray)
        case .actions:    return .indigo
        case .suggest:    return .yellow
        case .plugins:    return .brown
        case .history:    return .green
        case .advanced:   return .purple
        case .ocr:        return .teal
        case .models:     return .blue
        case .speech:     return .orange
        case .aiSetup:    return .mint
        case .moreApps:   return .cyan
        case .about:      return .pink
        }
    }

    /// Stable id stem for accessibility identifiers — never localized.
    var axID: String { "page_\(rawValue)" }

    static func block(_ block: Block) -> [SettingsPage] {
        allCases.filter { $0.block == block }
    }
}
