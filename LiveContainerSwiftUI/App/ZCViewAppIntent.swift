//
//  ZCViewAppIntent.swift
//  LiveContainerSwiftUI
//
//  「查看应用」快捷指令动作，对应 LiveContainer 的 ViewApp 意图：
//  在快捷指令里选择一个已安装的客体应用，运行后在 zContainer
//  中打开它。应用列表来自已加载的客体应用（与主屏幕同一份）。
//

import AppIntents
import Foundation

/// One installed guest app, as Shortcuts sees it.
struct ZCGuestAppEntity: AppEntity {
    /// `bundleIdentifier|relativeBundlePath`, the app's stable key.
    var id: String
    /// The name shown in Shortcuts.
    var name: String

    static var typeDisplayRepresentation: TypeDisplayRepresentation {
        TypeDisplayRepresentation(name: "应用")
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)")
    }

    static var defaultQuery = ZCGuestAppQuery()

    /// The entity for a loaded app model.
    init(app: LCAppModel) {
        self.id = "\(app.bundleIdentifier)|\(app.appInfo.relativeBundlePath ?? "")"
        self.name = app.displayName
    }
}

struct ZCGuestAppQuery: EntityQuery {
    func entities(for identifiers: [ZCGuestAppEntity.ID]) async throws -> [ZCGuestAppEntity] {
        let wanted = Set(identifiers)
        return await Self.allEntities().filter { wanted.contains($0.id) }
    }

    func suggestedEntities() async throws -> [ZCGuestAppEntity] {
        await Self.allEntities()
    }

    /// Every installed guest app, by name.
    @MainActor
    static func allEntities() -> [ZCGuestAppEntity] {
        DataManager.shared.model.apps
            .map(ZCGuestAppEntity.init(app:))
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }
}

extension ZCGuestAppQuery: EntityStringQuery {
    func entities(matching string: String) async throws -> [ZCGuestAppEntity] {
        await Self.allEntities().filter { $0.name.localizedCaseInsensitiveContains(string) }
    }
}

/// Opens a chosen guest app in zContainer, as tapping its icon does.
struct ZCViewAppIntent: AppIntent {
    static var title: LocalizedStringResource { "查看应用" }
    static var description: IntentDescription {
        "选择应用并在 zContainer 中打开它。"
    }
    static var openAppWhenRun: Bool { true }

    @Parameter(title: "应用")
    var app: ZCGuestAppEntity

    func perform() async throws -> some IntentResult {
        let model = await MainActor.run {
            DataManager.shared.model.apps.first {
                "\($0.bundleIdentifier)|\($0.appInfo.relativeBundlePath ?? "")" == app.id
            }
        }
        guard let model else {
            throw ZCViewAppIntentError.appNotFound(app.name)
        }
        try await model.runApp()
        return .result()
    }
}

enum ZCViewAppIntentError: LocalizedError {
    case appNotFound(String)

    var errorDescription: String? {
        switch self {
        case .appNotFound(let name):
            "找不到应用「\(name)」，它可能已被卸载。"
        }
    }
}
