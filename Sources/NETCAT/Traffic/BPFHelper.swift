import Foundation

/// Grants the admin group read-only access to /dev/bpf* (same idea as Wireshark's ChmodBPF), re-applied at boot by a
/// LaunchDaemon because macOS recreates the devices root-only. Read-only: NETCAT can observe packets, never inject.
enum BPFHelper {
    static let label = "com.ashen.netcat.bpf"
    static let plistPath = "/Library/LaunchDaemons/\(label).plist"

    /// Runs as root at boot: create a few devices (opening the last one clones the next) and open them to admin.
    static let grantScript = """
    i=0; while [ $i -lt 16 ]; do ( : < /dev/bpf$i ) >/dev/null 2>&1; i=$((i+1)); done; \
    chgrp admin /dev/bpf*; chmod g+r /dev/bpf*
    """

    static var isInstalled: Bool { FileManager.default.fileExists(atPath: plistPath) }

    static var hasAccess: Bool { FileManager.default.isReadableFile(atPath: "/dev/bpf0") }

    static func install() throws {
        try runAsAdmin(installScript, prompt: "NETCAT needs your password once to read website names from your network traffic.")
    }

    static var installScript: String {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0"><dict>
        <key>Label</key><string>\(label)</string>
        <key>ProgramArguments</key><array><string>/bin/sh</string><string>-c</string><string>\(xmlEscaped(grantScript))</string></array>
        <key>RunAtLoad</key><true/>
        </dict></plist>
        """
        return """
        set -e
        cat > '\(plistPath)' <<'NETCAT_EOF'
        \(plist)
        NETCAT_EOF
        chown root:wheel '\(plistPath)'
        chmod 644 '\(plistPath)'
        launchctl bootout system '\(plistPath)' 2>/dev/null || true
        launchctl bootstrap system '\(plistPath)'
        /bin/sh -c '\(grantScript)'
        """
    }

    static func uninstall() throws {
        let script = """
        launchctl bootout system '\(plistPath)' 2>/dev/null || true
        rm -f '\(plistPath)'
        chgrp wheel /dev/bpf*; chmod g-rw /dev/bpf*
        """
        try runAsAdmin(script, prompt: "NETCAT needs your password to remove its network helper.")
    }

    static func xmlEscaped(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;").replacingOccurrences(of: ">", with: "&gt;")
    }

    /// The script goes through a private temp file so no shell quoting has to survive AppleScript.
    private static func runAsAdmin(_ script: String, prompt: String) throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "netcat-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "run.sh")
        try script.write(to: file, atomically: true, encoding: .utf8)
        let source = "do shell script \"/bin/sh \" & quoted form of \"\(file.path)\" with prompt \"\(prompt)\" with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        if let error {
            throw NSError(domain: "NETCAT", code: error[NSAppleScript.errorNumber] as? Int ?? -1,
                          userInfo: [NSLocalizedDescriptionKey: error[NSAppleScript.errorMessage] as? String ?? "Admin command failed"])
        }
    }
}
