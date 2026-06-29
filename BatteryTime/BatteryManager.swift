import Foundation
import IOKit.ps

class BatteryManager: ObservableObject {
    @Published var batteryPercentage: Int = 0
    @Published var sfSymbolName: String = "battery.100"
    @Published var isCharging: Bool = false

    // Raw time data — nil means unknown/N/A
    @Published private(set) var minutesRemaining: Int? = nil
    @Published private(set) var minutesToFull: Int? = nil

    enum TimeState { case normal, calculating, acPower }
    @Published private(set) var timeState: TimeState = .calculating

    private var runLoopSource: CFRunLoopSource?

    init() {
        refresh()
        let ctx = Unmanaged.passUnretained(self).toOpaque()
        if let ref = IOPSNotificationCreateRunLoopSource({ ctx in
            guard let ctx else { return }
            let mgr = Unmanaged<BatteryManager>.fromOpaque(ctx).takeUnretainedValue()
            DispatchQueue.main.async { mgr.refresh() }
        }, ctx) {
            let source = ref.takeRetainedValue()
            runLoopSource = source
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }

    deinit {
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .defaultMode)
        }
    }

    func refresh() {
        let snapshot = IOPSCopyPowerSourcesInfo().takeRetainedValue()
        let sources = IOPSCopyPowerSourcesList(snapshot).takeRetainedValue() as Array

        for ps in sources {
            guard
                let desc = IOPSGetPowerSourceDescription(snapshot, ps)?.takeUnretainedValue() as? [String: Any],
                let type = desc[kIOPSTypeKey] as? String,
                type == kIOPSInternalBatteryType
            else { continue }

            let current = desc[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = desc[kIOPSMaxCapacityKey] as? Int ?? 100
            batteryPercentage = max > 0 ? Int(Double(current) / Double(max) * 100) : 0
            isCharging = desc[kIOPSIsChargingKey] as? Bool ?? false

            if isCharging {
                let mins = desc[kIOPSTimeToFullChargeKey] as? Int ?? -1
                minutesToFull = mins > 0 ? mins : nil
                minutesRemaining = nil
                timeState = .normal
            } else {
                minutesToFull = nil
                let mins = desc[kIOPSTimeToEmptyKey] as? Int ?? -1
                if mins > 0 {
                    minutesRemaining = mins
                    timeState = .normal
                } else {
                    minutesRemaining = nil
                    let secs = IOPSGetTimeRemainingEstimate()
                    switch secs {
                    case kIOPSTimeRemainingUnknown:   timeState = .calculating
                    case kIOPSTimeRemainingUnlimited: timeState = .acPower
                    default:
                        minutesRemaining = Int(secs / 60)
                        timeState = .normal
                    }
                }
            }

            sfSymbolName = symbol(pct: batteryPercentage, charging: isCharging)
            break
        }
    }

    func timeText(hourMinute: Bool) -> String {
        if isCharging {
            if let mins = minutesToFull {
                return "\(fmt(mins, hourMinute: hourMinute)) to full"
            }
            return "Charging"
        }
        switch timeState {
        case .calculating: return "Calculating…"
        case .acPower:     return "AC Power"
        case .normal:
            if let mins = minutesRemaining { return fmt(mins, hourMinute: hourMinute) }
            return "--"
        }
    }

    func statusLine(hourMinute: Bool) -> String {
        "\(batteryPercentage)% — \(isCharging ? "Charging" : timeText(hourMinute: hourMinute))"
    }

    private func fmt(_ total: Int, hourMinute: Bool) -> String {
        let h = total / 60, m = total % 60
        return hourMinute ? "\(h)h \(m)m" : String(format: "%d:%02d", h, m)
    }

    private func symbol(pct: Int, charging: Bool) -> String {
        if charging { return "battery.100.bolt" }
        switch pct {
        case 88...: return "battery.100"
        case 62...: return "battery.75"
        case 38...: return "battery.50"
        case 13...: return "battery.25"
        default:    return "battery.0"
        }
    }
}
