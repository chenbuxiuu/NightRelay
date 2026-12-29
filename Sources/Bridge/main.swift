import Foundation
import Darwin

do { try Receiver().listen() }
catch { print("NightRelay 连接组件未启动，请检查安装。"); exit(1) }

