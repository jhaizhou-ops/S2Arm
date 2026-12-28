// S2Arm（不是上游文件）：批量出包/安装的勾选规则。只算「这一格现在什么样、点下去变什么、按开始要做什么」，不碰作业，单测直接核。
import S2ArmAppleAdapter

/// 一款游戏在一个平台上：包出过没有、选的那台设备上是哪一份
struct BatchCell: Equatable {
    enum Look { case fresh, update, installed }
    /// 游戏库里有出好的包
    var packed = false
    /// 那个包建议重做
    var stale = false
    /// 设备上就是现有的这个包（Mac：包在就能玩）
    var current = false
    /// 设备上装着更旧的
    var old = false
    /// 出好有地方装：选了设备。Mac 没有安装这一步，一直是 false
    var device = false
    /// 正在出 / 排着要出
    var busy = false
    var mac = false

    var look: Look { !packed ? .fresh : old || (current && stale) ? .update : current ? .installed : .fresh }
    /// 不重做就没有新东西可传
    var needsRebuild: Bool { packed && current && (stale || mac) }
}

/// 按开始后，这一款要做的
struct BatchWork: Equatable {
    enum Kind { case pack, install, update }
    var pack: [ExportPlatform] = []
    var install: [ExportPlatform] = []
    var kind = Kind.install
    var isEmpty: Bool { pack.isEmpty && install.isEmpty }
}

struct BatchRow: Identifiable, Equatable {
    static let platforms: [ExportPlatform] = [.ios, .tvos, .android, .mac]
    let id: String
    let name: String
    /// 缺密钥、缺文件：只写原因，照样能勾
    var problem: String?
    /// 刚加入的：先勾好这几个平台
    var wanted: Set<ExportPlatform> = []
    var picked: Set<ExportPlatform> = []
    var rebuild = false
    /// 玩家自己点的「重新出包」；nil = 没点过，跟着建议走
    var rebuildChoice: Bool?
    /// 玩家动过这一款：读到新的设备状态也不改它的勾
    var touched = false

    /// 还没动过的，按现在的状态先勾好：可更新的、刚加入的
    mutating func seed(_ cells: [ExportPlatform: BatchCell]) {
        guard !touched else { return }
        picked = Set(cells.filter { p, c in !c.busy && (c.look == .update || (wanted.contains(p) && c.look != .installed)) }.keys)
        rebuild = cells.values.contains { $0.stale && !$0.busy }
        rebuildChoice = nil
    }

    mutating func set(_ p: ExportPlatform, _ on: Bool, _ cells: [ExportPlatform: BatchCell]) {
        guard let c = cells[p], !c.busy, picked.contains(p) != on else { return }
        touched = true
        if on {
            picked.insert(p)
            if c.needsRebuild { rebuild = true; if rebuildChoice == false { rebuildChoice = nil } }
            else if c.stale, rebuildChoice == nil { rebuild = true }
        } else {
            picked.remove(p)
            // 要更新的平台都取消了：自动勾上的重新出包跟着取消，玩家自己勾的不动
            if rebuildChoice == nil, c.stale || c.needsRebuild, !picked.contains(where: { cells[$0].map { $0.stale || $0.needsRebuild } ?? false }) { rebuild = false }
        }
    }

    mutating func setRebuild(_ on: Bool, _ cells: [ExportPlatform: BatchCell]) {
        guard rebuild != on else { return }
        touched = true; rebuild = on; rebuildChoice = on
        for (p, c) in cells where c.needsRebuild && !c.busy {
            if !on { picked.remove(p) } else if c.stale { picked.insert(p) }
        }
    }

    /// 重新出包那一格出不出：有出好的包才有得重出
    static func canRebuild(_ cells: [ExportPlatform: BatchCell]) -> Bool { cells.values.contains { $0.packed && !$0.busy } }

    func work(_ cells: [ExportPlatform: BatchCell]) -> BatchWork {
        var out = BatchWork()
        let free = Self.platforms.filter { cells[$0].map { !$0.busy } ?? false }
        for p in free {
            let c = cells[p]!
            guard picked.contains(p) else {
                // 建议重做、设备上没有的：重新出包先替玩家勾着，没勾平台就只重做
                if rebuild, rebuildChoice == nil, c.packed, c.stale, c.look == .fresh { out.pack.append(p) }
                continue
            }
            if !c.packed || (rebuild && (rebuildChoice == true || c.stale || c.needsRebuild)) { out.pack.append(p) }
            if c.device { out.install.append(p) }
        }
        if rebuild, picked.isEmpty, out.pack.isEmpty {
            let packed = free.filter { cells[$0]!.packed }, stale = packed.filter { cells[$0]!.stale }
            out.pack = stale.isEmpty ? packed : stale
        }
        if out.pack.contains(where: { !cells[$0]!.packed }) { out.kind = .pack }
        else if picked.contains(where: { cells[$0]?.look == .update }) { out.kind = .update }
        else if out.install.isEmpty { out.kind = .pack }
        return out
    }
}

/// 交给共用后端（pack/jobs/batch.py）的一款
struct BatchItem {
    let id: String, name: String
    var platforms: [String]
    /// 先只补 iPhone 包里变了的部分，补不齐再整款重出
    var update = false
    /// keep = 沿用现有的 Android 包，rebuild = 重出，nil = 没变就沿用
    var androidPackage: String?
    /// Android 包出好传到哪台；"" = 不传
    var androidSerial = ""
}
