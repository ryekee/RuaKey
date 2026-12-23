import SwiftUI

/// 设备传输类型 → 图标 + 标签 的**单一真源**。
/// 替代原本散落在 `SourcesView` / `DashboardView` 各自的 `deviceSymbol` / `transportLabel`。
/// 原始值来自 `kIOHIDTransportKey`（USB / Bluetooth / BluetoothLowEnergy / SPI / FIFO / Audio / …）。
enum TransportIcon {
    static func label(_ transport: String, deviceName: String? = nil) -> String {
        // Karabiner 的虚拟键盘是独立 HID 节点，transport 属性为空/unknown，且 HID 层
        // 不携带它对应的实体键盘信息；在 UI 中把这个明确的节点标成 Virtual，避免误导成
        // 未知的物理连接方式。其它 unknown 设备仍保留原始值。
        if transport.caseInsensitiveCompare("unknown") == .orderedSame,
           deviceName?.localizedCaseInsensitiveContains("karabiner") == true {
            return "Virtual"
        }
        switch transport {
        case "SPI":                return "Built-in"
        case "USB":                return "Wired"
        case "Bluetooth":          return "Bluetooth"
        case "BluetoothLowEnergy": return "Bluetooth LE"
        case "FIFO":               return "FIFO"
        case "Audio":              return "Audio"
        default:                   return transport
        }
    }

    static func iconName(_ transport: String) -> String {
        switch transport {
        case "SPI":                return "laptopcomputer"
        case "USB":                return "cable.connector"
        case "Bluetooth":          return "nerd.bluetooth"
        case "BluetoothLowEnergy": return "nerd.bluetooth.le"
        case "FIFO":               return "keyboard"
        case "Audio":              return "beats.headphones"
        default:                   return "keyboard.macwindow"
        }
    }
}

struct RKTransportIcon: View {
    let transport: String
    var size: CGFloat = 18
    var box: CGFloat = 22
    var color: Color = RKColor.amber
    var kind: RKIcon.Kind = .ui

    var body: some View {
        RKIcon(name: TransportIcon.iconName(transport), size: size, color: color, kind: kind)
            .frame(width: box, height: box)
    }
}
