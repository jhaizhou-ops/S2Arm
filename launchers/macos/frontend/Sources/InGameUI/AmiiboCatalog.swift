// SPDX-License-Identifier: Apache-2.0
// Copyright 2026 S2Arm contributors
import Foundation
import MachO

/// 内建的 amiibo 型号、六语名称、每款游戏里的效果。随库带着（launchers/macos/ingame_ui.sh 把 amiibo.json 链进 __DATA,__amiibo）。
/// 格式：models = [型号, 名称, 同名时加的词?]；names / effects / tags = 文字，每条按 langs 的顺序，没有译名的只有英文；
///   games = 程序号 → [[效果…], [型号…]]，没有游戏名
struct AmiiboCatalog {
    struct Model { let id: String, name: String, effects: [String] }
    /// 这款游戏用得到的；没有这款的资料时是全部、没有效果
    let models: [Model]
    let known: Bool
    private let all: [String: String]

    init(game: String, language: String, data: Data? = AmiiboCatalog.embedded()) {
        struct File: Decodable {
            let langs: [String], names: [[String]], effects: [[String]], tags: [[String]]
            let models: [Entry], games: [String: [[[Int]]]]
            struct Entry: Decodable {
                let id: String, name: Int, tag: Int?
                init(from decoder: Decoder) throws {
                    var list = try decoder.unkeyedContainer()
                    id = try list.decode(String.self); name = try list.decode(Int.self); tag = list.isAtEnd ? nil : try list.decode(Int.self)
                }
            }
        }
        guard let data, let file = try? JSONDecoder().decode(File.self, from: data) else { models = []; known = false; all = [:]; return }
        let at = file.langs.firstIndex(of: language) ?? 0
        func text(_ list: [String]) -> String { at < list.count && !list[at].isEmpty ? list[at] : list[0] }
        var effects: [Int: [String]] = [:]
        for part in file.games[game.uppercased()] ?? [] { for model in part[1] { effects[model, default: []] += part[0].map { text(file.effects[$0]) } } }
        known = !effects.isEmpty
        let shown = known ? effects.keys.sorted() : Array(file.models.indices)
        var same: [Int: Int] = [:]
        for index in shown { same[file.models[index].name, default: 0] += 1 }
        func title(_ index: Int, tagged: Bool) -> String {
            let model = file.models[index], name = text(file.names[model.name])
            return tagged ? ([name] + (model.tag.map { [text(file.tags[$0])] } ?? [])).joined(separator: " ") : name
        }
        models = shown.map { Model(id: file.models[$0].id, name: title($0, tagged: same[file.models[$0].name, default: 0] > 1), effects: effects[$0] ?? []) }
        all = Dictionary(file.models.indices.map { (file.models[$0].id, title($0, tagged: false)) }) { first, _ in first }
    }
    /// 不在这款清单里的型号（导入的、贴上型号用过的）也认得出名字
    func model(_ id: String) -> Model? { models.first { $0.id == id } ?? all[id].map { Model(id: id, name: $0, effects: []) } }

    static func embedded() -> Data? {
        var size: UInt = 0
        let header = #dsohandle.assumingMemoryBound(to: mach_header_64.self)
        guard let bytes = getsectiondata(header, "__DATA", "__amiibo", &size) else { return nil }
        return Data(bytesNoCopy: bytes, count: Int(size), deallocator: .none)
    }
}

/// 玩家导入的备份：复制一份放在 <库>/amiibo，原档不动。游戏写入时也写在这一份
struct AmiiboImports {
    let folder: URL?
    struct Item: Equatable { let file: String, id: String }
    private func filenames(in folder: URL) -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return files.filter { $0.lowercased().hasSuffix(".bin") && !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
    func list() -> [Item] {
        guard let folder else { return [] }
        return filenames(in: folder).compactMap { file in (try? Data(contentsOf: folder.appendingPathComponent(file))).flatMap(Self.model).map { Item(file: file, id: $0) } }
    }
    /// NTAG215 备份第 21、22 页的明文型号（同 services/S2A.Services/MacAmiibo.cs IdOf）。长度不对、型号全 0 = 不是完整的备份
    static func model(_ dump: Data) -> String? {
        guard (532...572).contains(dump.count) else { return nil }
        let id = dump.dropFirst(0x54).prefix(7).map { String(format: "%02x", $0) }.joined() + "02"
        return id == "0000000000000002" ? nil : id
    }
    /// 文件夹（连子文件夹）里大小对得上的 .bin；别的 .bin 常见，直接略过
    static func backups(in folder: URL) -> [URL] {
        let found = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.fileSizeKey], options: [.skipsHiddenFiles, .skipsPackageDescendants])
        return (found?.compactMap { $0 as? URL } ?? []).filter {
            $0.pathExtension.lowercased() == "bin" && (532...572).contains((try? $0.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        }.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
    }
    /// 一模一样的已经有了就不再放一份；同名但内容不同就加编号，不覆盖。放进去的档名、是不是新放的；不是备份返回 nil
    func add(_ source: URL) throws -> (file: String, new: Bool)? {
        guard let folder else { return nil }
        let dump = try Data(contentsOf: source)
        guard Self.model(dump) != nil else { return nil }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for file in filenames(in: folder) where (try? Data(contentsOf: folder.appendingPathComponent(file))) == dump { return (file, false) }
        let stem = source.deletingPathExtension().lastPathComponent
        var name = stem + ".bin", n = 2
        while FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) { name = "\(stem) \(n).bin"; n += 1 }
        try dump.write(to: folder.appendingPathComponent(name), options: .atomic)
        return (name, true)
    }
    func remove(_ file: String) throws { if let folder { try FileManager.default.removeItem(at: folder.appendingPathComponent(file)) } }
}
