import Foundation
import IOKit.hid

enum HIDDeviceKind: String, Codable, Sendable {
    case keyboard
    case mouse
}

struct HIDDeviceInfo: Identifiable, Hashable, Sendable {
    let id: String                  // 稳定 key: vendor-product-serial(or locationID)
    let vendorID: Int
    let productID: Int
    let displayName: String
    let transport: String           // 原始 kIOHIDTransportKey: "USB"/"Bluetooth"/"BluetoothLowEnergy"/"SPI"/"FIFO"/"Audio"/unknown。图标/标签见 TransportIcon。
    let serialNumber: String?
    let locationID: Int?
    var connected: Bool
    let kind: HIDDeviceKind

}

/// 设备 → 稳定 key 的映射。在 KeyboardMonitor 的回调线程里被读写，外部以快照方式访问。
final class HIDDeviceRegistry: @unchecked Sendable {
    private let lock = NSLock()
    private var devicePtrToID: [UnsafeMutableRawPointer: String] = [:]
    private var infos: [String: HIDDeviceInfo] = [:]
    /// 一个 stableKey → 当前在线的逻辑 IOHIDDevice 指针集合。同一物理键盘常暴露多个逻辑
    /// 设备（Keyboard + Consumer Control 两个顶层集合），共享同一 stableKey。connected 只在
    /// **最后一个**指针被移除时才置 false，避免某个 collection 先掉就误显示离线。
    private var keyToPtrs: [String: Set<UnsafeMutableRawPointer>] = [:]

    func register(_ device: IOHIDDevice) -> HIDDeviceInfo {
        let vendorID  = readInt(device, kIOHIDVendorIDKey) ?? 0
        let productID = readInt(device, kIOHIDProductIDKey) ?? 0
        let serial    = readString(device, kIOHIDSerialNumberKey)
        let locID     = readInt(device, kIOHIDLocationIDKey)
        let transport = readString(device, kIOHIDTransportKey) ?? "unknown"

        // 判断设备种类：matching dict 已经限定到 Keyboard/Keypad/Consumer/Mouse 四种 usage。
        // 同一物理设备可能对应多个逻辑 HID（如有些 wireless dongle 把鼠标和键盘合并），
        // 这里以「primary usage page/usage」判定，以鼠标 usage 为准。
        let primaryPage = readInt(device, kIOHIDPrimaryUsagePageKey) ?? 0
        let primaryUsage = readInt(device, kIOHIDPrimaryUsageKey) ?? 0
        let kind: HIDDeviceKind = {
            if primaryPage == kHIDPage_GenericDesktop && primaryUsage == kHIDUsage_GD_Mouse {
                return .mouse
            }
            return .keyboard
        }()

        let manufacturer = readString(device, kIOHIDManufacturerKey)
        let product      = readString(device, kIOHIDProductKey)
        let displayName: String = {
            if let product, !product.isEmpty { return product }
            if let manufacturer, !manufacturer.isEmpty { return manufacturer }
            return "Keyboard \(String(format: "%04X:%04X", vendorID, productID))"
        }()

        let stableKey: String
        if let serial, !serial.isEmpty {
            stableKey = "\(vendorID)-\(productID)-\(serial)"
        } else if let locID {
            stableKey = "\(vendorID)-\(productID)-loc\(locID)"
        } else {
            stableKey = "\(vendorID)-\(productID)"
        }

        let info = HIDDeviceInfo(
            id: stableKey,
            vendorID: vendorID,
            productID: productID,
            displayName: displayName,
            transport: transport,
            serialNumber: serial,
            locationID: locID,
            connected: true,
            kind: kind
        )

        lock.lock()
        let ptr = Unmanaged.passUnretained(device).toOpaque()
        devicePtrToID[ptr] = stableKey
        keyToPtrs[stableKey, default: []].insert(ptr)
        // 重连 / 多 collection：保留已有的非空 displayName / transport，别被某个字段更空的
        // collection（如 Consumer Control 有时 product 名为空、transport 为 unknown）覆盖掉。
        let result: HIDDeviceInfo
        if let existing = infos[stableKey] {
            let mergedName: String = {
                if (info.displayName.isEmpty || info.displayName.hasPrefix("Keyboard ")),
                   !existing.displayName.isEmpty { return existing.displayName }
                return info.displayName
            }()
            let mergedTransport = (info.transport == "unknown" && existing.transport != "unknown")
                ? existing.transport : info.transport
            result = HIDDeviceInfo(
                id: info.id, vendorID: info.vendorID, productID: info.productID,
                displayName: mergedName, transport: mergedTransport,
                serialNumber: info.serialNumber, locationID: info.locationID,
                connected: true, kind: info.kind
            )
            infos[stableKey] = result
        } else {
            infos[stableKey] = info
            result = info
        }
        lock.unlock()
        // 返回 merge 后的对象——曾经返回未 merge 的 info,UI 拿到的是 "Keyboard 04X:04X" 兜底名。
        return result
    }

    func unregister(_ device: IOHIDDevice) -> HIDDeviceInfo? {
        let ptr = Unmanaged.passUnretained(device).toOpaque()
        lock.lock()
        defer { lock.unlock() }
        guard let key = devicePtrToID.removeValue(forKey: ptr) else { return nil }
        if var ptrs = keyToPtrs[key] {
            ptrs.remove(ptr)
            keyToPtrs[key] = ptrs.isEmpty ? nil : ptrs
            // 同一物理设备还有别的逻辑 collection 在线 —— 不算离线，不回调移除。
            if !ptrs.isEmpty { return nil }
        }
        guard var info = infos[key] else { return nil }
        info.connected = false
        infos[key] = info
        return info
    }

    func id(for device: IOHIDDevice) -> String? {
        let ptr = Unmanaged.passUnretained(device).toOpaque()
        lock.lock(); defer { lock.unlock() }
        return devicePtrToID[ptr]
    }

    func snapshot() -> [HIDDeviceInfo] {
        lock.lock(); defer { lock.unlock() }
        return Array(infos.values)
    }

    /// 用 manager 当前的设备集合对账。回调丢失或只换 pointer 时，主动枚举仍能恢复映射；
    /// stable key 继续沿用 serial-first，不把临时 IORegistry pointer/locationID 持久化。
    @discardableResult
    func reconcile(_ devices: [IOHIDDevice]) -> [HIDDeviceInfo] {
        let currentPointers = Set(devices.map { Unmanaged.passUnretained($0).toOpaque() })

        lock.lock()
        let stalePointers = devicePtrToID.keys.filter { !currentPointers.contains($0) }
        for pointer in stalePointers {
            guard let key = devicePtrToID.removeValue(forKey: pointer) else { continue }
            keyToPtrs[key]?.remove(pointer)
        }
        for key in Array(keyToPtrs.keys) {
            guard keyToPtrs[key]?.isEmpty == true else { continue }
            keyToPtrs[key] = nil
            if var info = infos[key] {
                info.connected = false
                infos[key] = info
            }
        }
        lock.unlock()

        // register() 自己负责属性读取与 stable-key merge；这里保持同一条注册路径，避免
        // callback 与主动枚举产生两套设备身份规则。
        for device in devices { _ = register(device) }
        return snapshot()
    }

    /// IOHIDManager 重建前丢弃仅对旧 manager 有效的设备指针；持久化设备资料保留。
    func resetConnections() {
        lock.lock(); defer { lock.unlock() }
        devicePtrToID.removeAll()
        keyToPtrs.removeAll()
        for key in Array(infos.keys) {
            infos[key]?.connected = false
        }
    }

    // MARK: - Property readers

    private func readInt(_ device: IOHIDDevice, _ key: String) -> Int? {
        guard let value = IOHIDDeviceGetProperty(device, key as CFString) as? Int else { return nil }
        return value
    }

    private func readString(_ device: IOHIDDevice, _ key: String) -> String? {
        IOHIDDeviceGetProperty(device, key as CFString) as? String
    }
}
