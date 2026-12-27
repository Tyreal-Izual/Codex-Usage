import SwiftUI

struct HardwareDetails: View {
    let sample: JSONValue
    let language: Language
    private var l: Language { language }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 9) {
                ForEach(identifiedValues(sample["gpus"].items, key: { $0["name"].text })) { item in
                    gpuDetails(item.value)
                }
                if sample["gpus"].items.isEmpty {
                    Text(l.text("No NVIDIA GPU readings", "无 NVIDIA 显卡读数")).foregroundStyle(.secondary)
                }
                Divider()
                processor
                Divider()
                storage
            }.padding(.trailing, 5).frame(maxWidth: .infinity, alignment: .leading)
        }.frame(height: 398).font(.callout).monospacedDigit()
    }

    private func gpuDetails(_ gpu: JSONValue) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Divider()
            HStack {
                Text(HardwareFormat.gpuTitle(gpu)).font(.headline).foregroundStyle(DashboardTheme.accent)
                Spacer()
                Text(gpu["pstate"].text)
            }
            pair("GPU", HardwareFormat.reading(gpu["util_pct"], "%", decimals: 1))
            pair("VRAM", HardwareFormat.memory(gpu["memory_used_MiB"], gpu["memory_total_MiB"], scale: 1024))
            pair(l.text("SM clock", "SM 频率"), HardwareFormat.reading(gpu["sm_clock_MHz"], " MHz"))
            pair(l.text("Temperature / fan", "温度 / 风扇"),
                 HardwareFormat.reading(gpu["temp_C"], "°C") + " / " + HardwareFormat.reading(gpu["fan_target_pct"], "%"))
            pair(l.text("Power / limit", "功耗 / 上限"),
                 HardwareFormat.reading(gpu["power_W"], " W", decimals: 1) + " / " + HardwareFormat.reading(gpu["power_limit_W"], " W"))
        }
    }

    private var processor: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(sample["model"].text.isEmpty ? "CPU" : sample["model"].text).font(.headline).foregroundStyle(MeterPalette.sky)
            pair("CPU", HardwareFormat.reading(sample["cpu"], "%", decimals: 1) + " · " + HardwareFormat.reading(sample["temp"], "°C"))
            pair(l.text("Logical CPUs", "逻辑处理器"), HardwareFormat.reading(sample["cores"]))
            pair(l.text("P / E cores", "性能核 / 能效核"),
                 HardwareFormat.reading(sample["pMHz"], " GHz", scale: 1000, decimals: 2) + " / " +
                 HardwareFormat.reading(sample["eMHz"], " GHz", scale: 1000, decimals: 2))
            if sample["cpuWatts"].number != nil {
                pair(l.text("CPU power", "CPU 功耗"), HardwareFormat.reading(sample["cpuWatts"], " W", decimals: 1))
            }
            if !sample["mode"].text.isEmpty { pair(l.text("Power mode", "电源模式"), sample["mode"].text) }
            pair("RAM", HardwareFormat.memory(sample["used"], sample["total"], scale: 1_073_741_824))
            if !sample["fans"].object.isEmpty {
                Text(l.text("Case fans · RPM", "机箱风扇 · RPM")).font(.subheadline.weight(.semibold)).padding(.top, 3)
                let keys = sample["fans"].object.keys.sorted()
                Text(keys.map { "F" + $0.dropFirst(3) + "  " + HardwareFormat.reading(sample["fans"][$0]) }.joined(separator: "    "))
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var storage: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !sample["disks"].items.isEmpty {
                Text(l.text("Storage · used / free", "磁盘 · 已用 / 剩余")).font(.subheadline.weight(.semibold))
                ForEach(identifiedValues(sample["disks"].items, key: { $0["mount"].text })) { item in
                    let disk = item.value
                    pair(disk["mount"].text, HardwareFormat.reading(disk["used_pct"], "%") + " / " +
                         HardwareFormat.reading(disk["available_bytes"], " GiB", scale: 1_073_741_824, decimals: 1))
                        .foregroundStyle((disk["used_pct"].number ?? 0) >= 90 ? DashboardTheme.warning : DashboardTheme.ink)
                }
                Divider()
            }
            pair(l.text("Network", "网络"), "↓ " + HardwareFormat.rate(sample["rx"]) + "    ↑ " + HardwareFormat.rate(sample["tx"]))
        }
    }

    private func pair(_ title: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(title)
            Spacer(minLength: 0)
            Text(value).fontWeight(.medium).multilineTextAlignment(.trailing)
        }.accessibilityElement(children: .combine)
    }
}

extension HardwareFormat {
    static func rate(_ value: JSONValue) -> String {
        guard let number = value.number else { return "—" }
        let scale: Double = number >= 1048576 ? 1048576 : 1024
        return reading(value, scale == 1024 ? " KiB/s" : " MiB/s", scale: scale, decimals: 1)
    }
}

enum HardwareDemo {
    static let hosts = ["Lab 1", "Lab 2", "Studio PC"]
    static func platform(_ host: String) -> String { host == hosts.last ? "windows" : "linux" }
    static let samples: JSONValue = {
        func sample(pc: Bool) -> JSONValue {
            let gpu: JSONValue = .object([
                "name": .string("NVIDIA GeForce RTX 4090"), "pstate": .string(pc ? "P0" : "P2"),
                "util_pct": .number(pc ? 100 : 98), "memory_used_MiB": .number(pc ? 11981 : 14848),
                "memory_total_MiB": .number(24576), "temp_C": .integer(pc ? 63 : 72),
                "sm_clock_MHz": .integer(pc ? 2700 : 2745), "fan_target_pct": .integer(pc ? 31 : 52),
                "power_W": .number(pc ? 211.6 : 365.1), "power_limit_W": .integer(450)
            ])
            return .object([
                "state": .string("online"), "gpus": .array([gpu]), "model": .string(pc ? "Intel Core i9-14900KF" : "Intel Core i7-13700"),
                "cores": .integer(pc ? 32 : 24), "cpu": .number(pc ? 34.6 : 5.1), "temp": .integer(pc ? 69 : 88),
                "used": .number((pc ? 29 : 7.6) * 1073741824), "total": .number((pc ? 63.7 : 62.5) * 1073741824),
                "pMHz": .integer(pc ? 5370 : 2260), "eMHz": .integer(pc ? 4030 : 2060),
                "cpuWatts": pc ? .number(159.2) : .null, "mode": .string("Performance"),
                "fans": .object(["fan2": .integer(1400), "fan3": .integer(998)]),
                "rx": .integer(7120), "tx": .integer(3450),
                "disks": .array([.object(["mount": .string(pc ? "C:" : "/"), "used_pct": .integer(72), "available_bytes": .number(138e9)])])
            ])
        }
        return .object([hosts[0]: sample(pc: false), hosts[1]: .object(["state": .string("offline"),
                        "reason": .string("timeout"), "retry": .integer(30)]), hosts[2]: sample(pc: true)])
    }()
}
