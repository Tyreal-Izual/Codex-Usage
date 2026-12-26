import SwiftUI

/// Labels only. The common speed scale and vehicle animation never depend on a theme.
enum OrbTitles: String, CaseIterable {
    case vehicles, animals, wind, cosmos, cultivation, martial, magic, ranks, engineering, custom

    func title(_ l: Language) -> String {
        switch self {
        case .vehicles: l.text("Vehicles", "交通工具")
        case .animals: l.text("Animals", "动物")
        case .wind: l.text("Beaufort scale", "蒲福风级")
        case .cosmos: l.text("Cosmos", "宇宙")
        case .cultivation: l.text("Cultivation", "修真境界")
        case .martial: l.text("Martial arts", "武学境界")
        case .magic: l.text("Magic", "魔法位阶")
        case .ranks: l.text("Game ranks", "游戏段位")
        case .engineering: l.text("Engineering", "工程师职涯")
        case .custom: l.text("Custom", "自定义")
        }
    }

    func label(_ tier: SpeedScale.Tier, _ l: Language, custom: [String] = []) -> String {
        let names: String
        switch self {
        case .vehicles: return tier.name(l)
        case .custom:
            guard custom.indices.contains(tier.rawValue) else { return tier.name(l) }
            let label = custom[tier.rawValue].trimmingCharacters(in: .whitespacesAndNewlines)
            return label.isEmpty ? tier.name(l) : label
        case .animals:
            names = l.text("Asleep|Snail|Turtle|Hedgehog|Otter|Rabbit|Fox|Wolf|Horse|Gazelle|Cheetah|Swift|Eagle|Falcon",
                           "休眠|蜗牛|海龟|刺猬|水獭|白兔|赤狐|灰狼|骏马|羚羊|猎豹|雨燕|金雕|游隼")
        case .wind:
            names = l.text("Calm|Light air|Light breeze|Gentle breeze|Moderate breeze|Fresh breeze|Strong breeze|Near gale|Gale|Strong gale|Storm|Violent storm|Hurricane|Beyond scale",
                           "无风|软风|轻风|微风|和风|清劲风|强风|疾风|大风|烈风|狂风|暴风|飓风|超强飓风")
        case .cosmos:
            names = l.text("Stardust|Meteor|Comet|Moon|Planet|Gas giant|Star|Red giant|Supernova|Pulsar|Nebula|Galaxy|Quasar|Big Bang",
                           "星尘|流星|彗星|卫星|行星|气态巨星|恒星|红巨星|超新星|脉冲星|星云|星系|类星体|宇宙大爆炸")
        case .cultivation:
            names = l.text("Mortal|Initiate|Qi|Foundation|Core|Nascent soul|Spirit|Void|Unity|Ascendant|Immortal|Celestial|Sage|Eternal",
                           "凡人|入门|炼气|筑基|金丹|元婴|化神|炼虚|合体|大乘|渡劫|真仙|仙尊|永恒")
        case .martial:
            names = l.text("Resting|Novice|Apprentice|Disciple|Adept|Fighter|Veteran|Expert|Champion|Master|Grandmaster|Legend|Myth|Peerless",
                           "静坐|初学|学徒|门人|入室|武者|侠客|高手|大侠|掌门|宗师|大宗师|武圣|天下无双")
        case .magic:
            names = l.text("Dormant|Spark|Charm|Apprentice|Caster|Adept|Mage|Wizard|Sorcerer|Enchanter|Sage|Archmage|Oracle|Ascended",
                           "沉睡|火花|符咒|学徒|施法者|术士|法师|巫师|魔导师|咒术师|贤者|大魔导师|先知|超凡")
        case .ranks:
            names = l.text("Unranked|Iron|Bronze|Silver|Gold|Platinum|Emerald|Diamond|Elite|Master|Grandmaster|Champion|Legend|Apex",
                           "未定级|黑铁|青铜|白银|黄金|铂金|翡翠|钻石|精英|大师|宗师|王者|传奇|巅峰")
        case .engineering:
            names = l.text("Offline|Learner|Intern|Junior|Developer|Senior|Lead|Staff|Architect|Principal|Director|VP|Fellow|CTO",
                           "下班|见习|实习生|初级工程师|工程师|高级工程师|技术组长|资深工程师|架构师|首席工程师|技术总监|技术副总裁|研究员|CTO")
        }
        let parts = names.split(separator: "|")
        return parts.indices.contains(tier.rawValue) ? String(parts[tier.rawValue]) : tier.name(l)
    }
}

struct OrbTitleEditor: View {
    @Binding var profile: OrbProfile
    let language: Language
    @Environment(\.dismiss) private var dismiss
    @State private var titles = Array(repeating: "", count: SpeedScale.Tier.allCases.count)

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(language.text("Speed titles", "自定义速度称号")).font(.headline)
            ScrollView {
                Grid(alignment: .leading, verticalSpacing: 6) {
                    ForEach(SpeedScale.Tier.allCases, id: \.rawValue) { tier in
                        GridRow {
                            Text(tier.name(language)).foregroundStyle(.secondary)
                            TextField(tier.name(language), text: $titles[tier.rawValue])
                                .textFieldStyle(.roundedBorder).labelsHidden()
                        }
                    }
                }
            }.frame(height: 320)
            HStack {
                Button(language.text("Cancel", "取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(language.text("Save", "保存")) {
                    var next = profile
                    next.customTitles = titles.map { String($0.trimmingCharacters(in: .whitespacesAndNewlines).prefix(24)) }
                    next.theme = OrbTitles.custom.rawValue
                    profile = next
                    dismiss()
                }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(16).frame(width: 320)
        .onAppear {
            for i in titles.indices where profile.customTitles.indices.contains(i) { titles[i] = profile.customTitles[i] }
        }
    }
}
