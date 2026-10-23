import OSLog

/// `log stream --predicate 'subsystem == "com.gregg.tideline"'` shows all of it.
enum Log {
    private static let subsystem = "com.gregg.tideline"

    static let app = Logger(subsystem: subsystem, category: "app")
    static let capture = Logger(subsystem: subsystem, category: "capture")
    static let hotkey = Logger(subsystem: subsystem, category: "hotkey")
    static let editor = Logger(subsystem: subsystem, category: "editor")
    static let export = Logger(subsystem: subsystem, category: "export")
    static let gestures = Logger(subsystem: subsystem, category: "gestures")
    static let browsers = Logger(subsystem: subsystem, category: "browsers")
    static let apps = Logger(subsystem: subsystem, category: "apps")
}
