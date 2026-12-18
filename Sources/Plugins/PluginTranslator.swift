import Foundation
import PluginModel
import PluginSupervisor

/// A plugin as the engine of a system-translate action
/// (`engine: "plugin:<plugin id>/<translator id>"`, docs section 10). QDuo
/// still decides the target, what happens to text already in it, and converts
/// between Simplified and Traditional Chinese itself; the plugin only
/// translates. A failure is shown, never replaced by another engine.
enum PluginTranslator {
    private static let log = FileLog("PopBar.PluginTranslate")

    enum Failure: Error, Equatable {
        case noTarget
        case alreadyInTarget(String)
        case notInstalled(String)
        case unsupported(String)
        case plugin(String)
        case cancelled
    }

    /// Main actor: reads the installed plugins' manifests.
    @MainActor
    static func translate(_ text: String, engine: String, to targetID: String?, second secondID: String?) async -> Result<String, Failure> {
        guard let targetID = targetID?.trimmingCharacters(in: .whitespaces), !targetID.isEmpty else { return .failure(.noTarget) }
        guard let (pluginRaw, translatorID) = PluginTranslatorRules.parse(engine: engine),
              case .success(let plugin) = PluginID.parse(pluginRaw),
              let translator = PluginRuntime.shared.model.plugins.first(where: { $0.id == plugin })?
                .manifest?.translators.first(where: { $0.id == translatorID }) else {
            return .failure(.notInstalled(engine))
        }
        let locales = Locale.preferredLanguages
        let preferred = TranslateDecision.preferredLanguages(targetID: targetID, secondSetting: secondID, locales: locales)
        let firstIsChinese = TranslateDecision.isChinese(TranslateDecision.language(ofTargetID: targetID))
        let detected = await Task.detached {
            LanguageDetection.resolve(text: text, preferred: preferred, firstIsChinese: firstIsChinese) {
                LanguageDetection.rawHypotheses($0, preferred: preferred)
            }
        }.value
        let to: String
        switch TranslateDecision.decide(source: detected, targetID: targetID, secondSetting: secondID, locales: locales) {
        case .alreadyInTarget(let language): return .failure(.alreadyInTarget(language))
        case .convertChinese(let target):
            return .success(target == "zh-Hant" ? LanguageDetection.toTraditional(text) : LanguageDetection.toSimplified(text))
        case .translate(_, let target): to = target
        }
        guard let sendTo = PluginTranslatorRules.match(to, in: translator.languages) else {
            return .failure(.unsupported(to))
        }
        let from = detected.flatMap { PluginTranslatorRules.match($0, in: translator.languages) }
        let call = PluginRuntime.shared.translate(plugin, translator: translatorID, text: text, from: from, to: sendTo)
        let outcome = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in call.onFinish = { continuation.resume(returning: $0) } }
        } onCancel: {
            PluginRuntime.shared.cancel(call)
        }
        switch outcome {
        case .finished(.text(let out), _), .finished(.markdown(let out), _):
            log.info("\(text.count) char(s), \(detected ?? "auto") → \(sendTo) by \(engine)")
            return .success(out)
        case .finished:
            return .failure(.plugin(L("plugins.failure.invalidResult")))
        case .failed(.cancelled):
            return .failure(.cancelled)
        case .failed(let failure):
            return .failure(.plugin(PluginText.failure(failure)))
        }
    }

    /// For the editor: every installed translator, by engine name.
    @MainActor
    static func engines() -> [(engine: String, name: String, languages: [String])] {
        PluginRuntime.shared.model.plugins.flatMap { plugin in
            (plugin.manifest?.translators ?? []).map { t in
                (PluginTranslatorRules.engine(plugin: plugin.id.rawValue, translator: t.id),
                 t.title.resolved(preferredLanguages: Locale.preferredLanguages) + " (\(plugin.name))", t.languages)
            }
        }
    }
}
