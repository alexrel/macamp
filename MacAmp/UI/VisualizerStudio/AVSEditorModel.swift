import Cocoa
import SwiftUI
import CAVS
import UniformTypeIdentifiers

/// Effect names as AVS 2.6.1 (Winamp 2.95) shows them, where libavs words them differently.
enum AVSEffectNames {
    private static let classic = [
        "Set Render Mode": "Set render mode", "Clear Screen": "Clear screen", "On Beat Clear": "OnBeat Clear",
        "Oscilloscope Star": "Oscilliscope Star", "SVP": "SVP Loader", "Video": "AVI", "Unique Tone": "Unique tone",
    ]
    /// The 45 effects of 2.6.1 (libavs names); the rest (2.81 and the fork's) go in a separate submenu
    static let classicEffects: Set<String> = [
        "Simple", "Dot Plane", "Oscilloscope Star", "Fadeout", "Blitter Feedback", "On Beat Clear", "Blur", "Bass Spin",
        "Moving Particle", "Roto Blitter", "SVP", "Colorfade", "Color Clip", "Rotating Stars", "Ring", "Movement",
        "Scatter", "Dot Grid", "Buffer Save", "Dot Fountain", "Water", "Comment", "Brightness", "Interleave", "Grain",
        "Clear Screen", "Mirror", "Starfield", "Text", "Bump", "Mosaic", "Water Bump", "Video", "Custom BPM", "Picture",
        "Dynamic Distance Modifier", "SuperScope", "Invert", "Unique Tone", "Timescope", "Set Render Mode",
        "Interferences", "Dynamic Shift", "Dynamic Movement", "Fast Brightness",
    ]
    static let groups = ["Render", "Trans", "Misc"]
    /// libavs' name of the container effect
    static let effectList = "Effect List"

    static func title(group: String, name: String) -> String {
        switch name {
        case "Root": return "Main"
        case effectList: return "Effect list"
        default:
            let shown = classic[name] ?? name
            return group.isEmpty ? shown : "\(group) / \(shown)"
        }
    }
}

/// The "Winamp AVS Editor" model: the preset tree and the selected effect's parameters, through libavs' editor API.
@MainActor
final class AVSEditorModel: ObservableObject {
    struct Node: Identifiable, Equatable {
        let id: AVS_Component_Handle
        let title: String
        let depth: Int
        let enabled: Bool
        let canHaveChildren: Bool
        /// For the dotted branches: the last of its siblings, and for each level above it whether a stem goes on down
        var isLast = true
        var stems: [Bool] = []
    }
    struct Effect: Identifiable {
        let id: AVS_Effect_Handle
        let group: String
        let name: String
        var title: String { AVSEffectNames.classic(name) }
    }
    struct Parameter: Identifiable {
        let id: AVS_Parameter_Handle
        let info: AVS_Parameter_Info
        var name: String { String(cString: info.name) }
    }

    @Published private(set) var nodes: [Node] = []
    @Published var selected: AVS_Component_Handle = 0
    @Published private(set) var status = ""
    /// Bumped after every change the panel has to re-read
    @Published private(set) var revision = 0
    private(set) var effects: [Effect] = []
    private var shownHandle: AVS_Handle = 0
    private var shownPreset: URL?

    /// The Studio view whose AVS is edited (tests hand in their own)
    var studioProvider: () -> RetroVisualizerView? = { PlayerCoordinator.shared.visualizerStudioWindow?.studioView }
    var studio: RetroVisualizerView? { studioProvider() }
    var view: AVSView? { studio?.avsView }
    var avs: AVS_Handle { view?.handle ?? 0 }

    /// Follows the engine: a random switch or a transition swaps it, and the tree is read again.
    func tick() {
        if avs != shownHandle || view?.presetURL != shownPreset { refresh() }
        guard let view else {
            status = "AVS is not running"
            return
        }
        let size = view.renderSize.width > 0 ? view.renderSize : AVSView.renderSize(for: view.bounds.size)
        status = "\(AVSView.fpsText(view.fps, size)) - \(view.presetName)"
    }

    func refresh() {
        shownHandle = avs
        shownPreset = view?.presetURL
        guard shownHandle != 0 else {
            nodes = []
            effects = []
            return
        }
        if effects.isEmpty {
            var count: UInt32 = 0
            if let list = avs_effect_library(avs, &count) {
                effects = (0..<Int(count)).compactMap { i in
                    var info = AVS_Effect_Info()
                    guard avs_effect_info(avs, list[i], &info), info.is_user_creatable else { return nil }
                    return Effect(id: list[i], group: String(cString: info.group), name: String(cString: info.name))
                }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
            }
        }
        var result: [Node] = []
        func walk(_ component: AVS_Component_Handle, depth: Int, isLast: Bool = true, stems: [Bool] = []) {
            var info = AVS_Effect_Info()
            avs_effect_info(avs, avs_component_effect(avs, component), &info)
            var properties = AVS_Component_Properties()
            avs_component_properties_get(avs, component, &properties)
            result.append(Node(id: component, title: AVSEffectNames.title(group: String(cString: info.group), name: String(cString: info.name)),
                               depth: depth, enabled: properties.enabled, canHaveChildren: info.can_have_child_components,
                               isLast: isLast, stems: stems))
            var count: UInt32 = 0
            guard let children = avs_component_children(avs, component, &count) else { return }
            let handles = (0..<Int(count)).map { children[$0] } // the array is invalidated by the next call
            // Main's children hang off Main's own stem; deeper ones keep their parent's line while it has siblings below
            let childStems = depth == 0 ? [] : stems + [!isLast]
            for (index, child) in handles.enumerated() {
                walk(child, depth: depth + 1, isLast: index == handles.count - 1, stems: childStems)
            }
        }
        walk(avs_component_root(avs), depth: 0)
        nodes = result
        if !result.contains(where: { $0.id == selected }) { selected = result.first?.id ?? 0 }
        revision += 1
    }

    // MARK: Tree commands (+, -, x2, drag)

    func add(_ effect: Effect) {
        let node = nodes.first { $0.id == selected }
        let position = node?.depth == 0 || node?.canHaveChildren == true ? AVS_COMPONENT_POSITION_CHILD : AVS_COMPONENT_POSITION_AFTER
        let created = avs_component_create(avs, effect.id, node?.id ?? 0, position)
        if created != 0 { selected = created }
        refresh()
    }

    func removeSelected() {
        guard let node = nodes.first(where: { $0.id == selected }), node.depth > 0 else { return }
        avs_component_delete(avs, node.id)
        refresh()
    }

    func duplicateSelected() {
        guard let node = nodes.first(where: { $0.id == selected }), node.depth > 0 else { return }
        let copy = avs_component_duplicate(avs, node.id)
        if copy != 0 { selected = copy }
        refresh()
    }

    /// Dropped on a row: into it if it is a list, otherwise before it.
    func move(_ component: AVS_Component_Handle, onto target: AVS_Component_Handle) {
        guard component != target, let node = nodes.first(where: { $0.id == target }) else { return }
        let position = node.canHaveChildren ? AVS_COMPONENT_POSITION_CHILD : AVS_COMPONENT_POSITION_BEFORE
        guard node.depth > 0 || position == AVS_COMPONENT_POSITION_CHILD else { return }
        avs_component_move(avs, component, target, position)
        refresh()
    }

    func setEnabled(_ enabled: Bool) {
        var properties = AVS_Component_Properties()
        avs_component_properties_get(avs, selected, &properties)
        properties.enabled = enabled
        avs_component_properties_set(avs, selected, properties)
        refresh()
    }

    // MARK: Parameters

    var selectedEffect: AVS_Effect_Handle { avs_component_effect(avs, selected) }
    var selectedNode: Node? { nodes.first { $0.id == selected } }

    func effectHelp() -> String {
        var info = AVS_Effect_Info()
        guard avs_effect_info(avs, selectedEffect, &info) else { return "" }
        return String(cString: info.help)
    }

    func parameters(_ handles: UnsafePointer<AVS_Parameter_Handle>?, count: Int) -> [Parameter] {
        guard let handles else { return [] }
        return (0..<count).compactMap { i in
            var info = AVS_Parameter_Info()
            guard avs_parameter_info(avs, selectedEffect, handles[i], &info), info.type != AVS_PARAM_INVALID else { return nil }
            return Parameter(id: handles[i], info: info)
        }
    }

    var selectedParameters: [Parameter] {
        var info = AVS_Effect_Info()
        guard avs_effect_info(avs, selectedEffect, &info) else { return [] }
        let all = parameters(info.parameters, count: Int(info.parameters_length))
        // Main shows only "Clear every frame"; the rest of Root is preset metadata
        return selectedNode?.depth == 0 ? all.filter { $0.info.type == AVS_PARAM_BOOL } : all
    }

    func bool(_ p: AVS_Parameter_Handle, _ path: [Int64] = []) -> Bool {
        var path = path
        return avs_parameter_get_bool(avs, selected, p, UInt32(path.count), &path)
    }
    func int(_ p: AVS_Parameter_Handle, _ path: [Int64] = []) -> Int64 {
        var path = path
        return avs_parameter_get_int(avs, selected, p, UInt32(path.count), &path)
    }
    func float(_ p: AVS_Parameter_Handle, _ path: [Int64] = []) -> Double {
        var path = path
        return avs_parameter_get_float(avs, selected, p, UInt32(path.count), &path)
    }
    func color(_ p: AVS_Parameter_Handle, _ path: [Int64] = []) -> UInt64 {
        var path = path
        return avs_parameter_get_color(avs, selected, p, UInt32(path.count), &path)
    }
    func string(_ p: AVS_Parameter_Handle, _ path: [Int64] = []) -> String {
        var path = path
        return avs_parameter_get_string(avs, selected, p, UInt32(path.count), &path).map { String(cString: $0) } ?? ""
    }
    func listLength(_ p: AVS_Parameter_Handle, _ path: [Int64] = []) -> Int {
        var path = path
        return Int(avs_parameter_list_length(avs, selected, p, UInt32(path.count), &path))
    }

    func set(_ p: AVS_Parameter_Handle, bool value: Bool, _ path: [Int64] = []) {
        var path = path
        _ = avs_parameter_set_bool(avs, selected, p, value, UInt32(path.count), &path)
        revision += 1
    }
    func set(_ p: AVS_Parameter_Handle, int value: Int64, _ path: [Int64] = []) {
        var path = path
        _ = avs_parameter_set_int(avs, selected, p, value, UInt32(path.count), &path)
        revision += 1
    }
    func set(_ p: AVS_Parameter_Handle, float value: Double, _ path: [Int64] = []) {
        var path = path
        _ = avs_parameter_set_float(avs, selected, p, value, UInt32(path.count), &path)
        revision += 1
    }
    func set(_ p: AVS_Parameter_Handle, color value: UInt64, _ path: [Int64] = []) {
        var path = path
        _ = avs_parameter_set_color(avs, selected, p, value, UInt32(path.count), &path)
        revision += 1
    }
    func set(_ p: AVS_Parameter_Handle, string value: String, _ path: [Int64] = []) {
        var path = path
        _ = avs_parameter_set_string(avs, selected, p, value, UInt32(path.count), &path)
    }
    func run(_ p: AVS_Parameter_Handle, _ path: [Int64] = []) {
        var path = path
        _ = avs_parameter_run_action(avs, selected, p, UInt32(path.count), &path)
        revision += 1
    }
    /// `path`: the indices of the lists this one is nested in
    func addListElement(_ p: AVS_Parameter_Handle, _ path: [Int64] = []) {
        var path = path
        let end = Int64(listLength(p, path))
        _ = avs_parameter_list_element_add(avs, selected, p, end, 0, nil, UInt32(path.count), &path)
        revision += 1
    }
    func removeListElement(_ p: AVS_Parameter_Handle, _ path: [Int64] = []) {
        var path = path
        let last = Int64(listLength(p, path) - 1)
        _ = avs_parameter_list_element_remove(avs, selected, p, last, UInt32(path.count), &path)
        revision += 1
    }

    // MARK: Preset menu

    func loadPreset() {
        let panel = NSOpenPanel()
        panel.directoryURL = AVSPresets.folder
        panel.allowedContentTypes = [AVSPresets.contentType]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        studio?.loadAVSPreset(url)
        refresh()
    }

    func savePreset() {
        let panel = NSSavePanel()
        panel.directoryURL = view?.presetURL?.deletingLastPathComponent() ?? AVSPresets.folder
        let name = view?.presetName ?? ""
        panel.nameFieldStringValue = name.isEmpty ? "untitled" : name
        panel.allowedContentTypes = [AVSPresets.contentType]
        guard panel.runModal() == .OK, let url = panel.url, let view else { return }
        if view.save(to: url) {
            studio?.loadAVSPreset(url)
        } else {
            Win32Dialog.inform(title: "AVS", message: "Could not save \(url.lastPathComponent).")
        }
        refresh()
    }

    func newPreset() {
        view?.loadEmpty()
        refresh()
    }
}

extension AVSEffectNames {
    static func classic(_ name: String) -> String { title(group: "", name: name) }
}
