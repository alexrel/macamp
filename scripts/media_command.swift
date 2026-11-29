// Sends a system media command to the Now Playing app, like AirPods ear detection does (issue #10).
// Usage: swift scripts/media_command.swift pause|play|toggle|stop [count]
import Foundation

let commands: [String: UInt32] = ["play": 0, "pause": 1, "toggle": 2, "stop": 3] // MRMediaRemoteCommand values
let args = CommandLine.arguments
guard args.count >= 2, let command = commands[args[1]] else {
    print("usage: swift scripts/media_command.swift pause|play|toggle|stop [count]")
    exit(1)
}
let count = args.count >= 3 ? max(1, Int(args[2]) ?? 1) : 1

guard let handle = dlopen("/System/Library/PrivateFrameworks/MediaRemote.framework/MediaRemote", RTLD_NOW),
      let symbol = dlsym(handle, "MRMediaRemoteSendCommand") else {
    print("MediaRemote is not available")
    exit(1)
}
typealias SendCommand = @convention(c) (UInt32, CFDictionary?) -> Bool
let send = unsafeBitCast(symbol, to: SendCommand.self)

for i in 1...count {
    print("\(args[1]) \(i)/\(count): \(send(command, nil) ? "sent" : "refused")")
    RunLoop.main.run(until: Date().addingTimeInterval(1)) // let the command go out before the next one
}
