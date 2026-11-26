import Foundation

private enum Constants {
    static let timerKey = "timer"
    static let actionKey = "action"
    static let off = "Off"
    static let endOfTrack = "At end of current track"
    static let fadeout = "Stop with fadeout"
    static let stop = "Stop"
    static let pause = "Pause"
    static let secondsPerMinuteEnvironment = "GEN_SLEEP_SECONDS_PER_MINUTE"
    static let defaultSecondsPerMinute = 60.0
    static let statusOff = "Sleep timer: off"
}

private final class Output {
    private let lock = NSLock()

    func send(_ object: [String: Any]) {
        guard JSONSerialization.isValidJSONObject(object),
              var data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]) else { return }
        data.append(0x0a)
        lock.lock()
        FileHandle.standardOutput.write(data)
        lock.unlock()
    }
}

private final class SleepTimer {
    private let queue = DispatchQueue(label: "MacAmpSleepTimer")
    private let output = Output()
    private var timer = Constants.off
    private var action = Constants.fadeout
    private var work: DispatchWorkItem?
    private let secondsPerMinute: Double

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        // shortcut: this environment override makes the build self-check finish in one second; MacAmp never sets it.
        secondsPerMinute = environment[Constants.secondsPerMinuteEnvironment].flatMap(Double.init)
            .flatMap { $0 > 0 ? $0 : nil } ?? Constants.defaultSecondsPerMinute
    }

    func run() {
        while let line = readLine() {
            guard let data = line.data(using: .utf8),
                  let event = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let keepRunning = queue.sync { handle(event) }
            if !keepRunning { return }
        }
        queue.sync { cancel() }
    }

    private func handle(_ event: [String: Any]) -> Bool {
        switch event["event"] as? String {
        case "hello":
            guard let settings = event["settings"] as? [String: Any] else { return true }
            action = settings[Constants.actionKey] as? String ?? Constants.fadeout
            let restored = settings[Constants.timerKey] as? String ?? Constants.off
            timer = Constants.off
            if restored != Constants.off {
                output.send(["cmd": "setting", "key": Constants.timerKey, "value": Constants.off])
            }
        case "settings":
            if let settings = event["settings"] as? [String: Any] { apply(settings) }
        case "state":
            if event["state"] as? String == "stopped", timer == Constants.endOfTrack {
                timer = Constants.off
                // A manual Stop leaves MacAmp's Stop after current flag on; the timer that set it clears it
                output.send(["cmd": "stop_after_current", "on": false])
                output.send(["cmd": "setting", "key": Constants.timerKey, "value": Constants.off])
                output.send(["cmd": "status", "text": Constants.statusOff])
            }
        case "quit":
            cancel()
            return false
        default:
            break
        }
        return true
    }

    private func apply(_ settings: [String: Any]) {
        let nextAction = settings[Constants.actionKey] as? String ?? action
        let nextTimer = settings[Constants.timerKey] as? String ?? timer
        action = [Constants.fadeout, Constants.stop, Constants.pause].contains(nextAction) ? nextAction : Constants.fadeout
        guard nextTimer != timer else { return }

        let previous = timer
        cancel()
        timer = nextTimer
        if previous == Constants.endOfTrack, nextTimer != Constants.endOfTrack {
            output.send(["cmd": "stop_after_current", "on": false])
        }
        if nextTimer == Constants.off {
            output.send(["cmd": "status", "text": Constants.statusOff])
        } else if nextTimer == Constants.endOfTrack {
            output.send(["cmd": "stop_after_current", "on": true])
            output.send(["cmd": "status", "text": "Sleep timer: end of current track"])
        } else if let minutes = minutes(from: nextTimer) {
            output.send(["cmd": "status", "text": "Sleep timer: \(minutes) min"])
            schedule(minutes: minutes, setting: nextTimer)
        } else {
            timer = Constants.off
            output.send(["cmd": "setting", "key": Constants.timerKey, "value": Constants.off])
        }
    }

    private func minutes(from value: String) -> Int? {
        guard let first = value.split(separator: " ").first, let minutes = Int(first), minutes > 0 else { return nil }
        return minutes
    }

    private func schedule(minutes: Int, setting: String) {
        let work = DispatchWorkItem { [weak self] in self?.fire(setting: setting) }
        self.work = work
        queue.asyncAfter(wallDeadline: .now() + secondsPerMinute * Double(minutes), execute: work)
    }

    private func fire(setting: String) {
        guard timer == setting else { return }
        let command = action == Constants.stop ? "stop" : action == Constants.pause ? "pause" : "fadeout"
        output.send(["cmd": command])
        timer = Constants.off
        work = nil
        output.send(["cmd": "setting", "key": Constants.timerKey, "value": Constants.off])
        output.send(["cmd": "status", "text": Constants.statusOff])
    }

    private func cancel() {
        work?.cancel()
        work = nil
    }
}

SleepTimer().run()
