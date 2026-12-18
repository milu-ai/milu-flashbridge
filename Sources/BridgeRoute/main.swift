import Foundation
import BridgeCore
import Darwin

let args = CommandLine.arguments
guard args.count == 4, args[1] == "--session", let session = UUID(uuidString: args[2]),
      let uid = uid_t(args[3]), uid > 0, geteuid() == 0 else { exit(64) }
// The session socket is the lifeline. Terminate through its read timeout
// instead of abandoning a half-applied PF configuration on SIGHUP.
signal(SIGHUP, SIG_IGN)
signal(SIGPIPE, SIG_IGN)
do { try RouteWorker.run(id: session, user: uid) }
catch { exit(1) }
