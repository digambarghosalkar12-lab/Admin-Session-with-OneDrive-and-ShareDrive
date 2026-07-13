#!/bin/zsh
# Admin Session - single-script Jamf installer
#
# Purpose:
#   Build and install the Swift application directly on the managed Mac.
#
# Requirements on every target Mac:
#   - macOS 13+
#   - Xcode Command Line Tools or Xcode
#   - swiftc
#   - macOS SDK containing ScreenCaptureKit
#
# Jamf parameters:
#   $4 = reverse-DNS prefix, e.g. com.example (default: com.company)
#   $5 = optional code-signing identity (default: ad-hoc "-")
#   $6 = organization display name (default: Company)
#
# This script creates:
#   /Library/Application Support/AdminSession/Admin Session.app
#   /Library/Application Support/AdminSession/bin/AdminSessionUploader
#   /Library/Application Support/AdminSession/bin/adminsession-watchdog.sh
#   /Library/Application Support/AdminSession/bin/request-admin-session.sh
#   /Library/LaunchDaemons/<prefix>.adminsession.uploader.plist
#   /Library/LaunchDaemons/<prefix>.adminsession.watchdog.plist
#   /Library/Application Support/AdminSession/Jamf-EA-*.sh
#
# The Self Service policy should run:
#   /Library/Application Support/AdminSession/bin/request-admin-session.sh
#
set -euo pipefail

ORG_PREFIX="${4:-com.company}"
SIGN_IDENTITY="${5:--}"
ORG_NAME="${6:-Company}"

BASE="/Library/Application Support/AdminSession"
APP="${BASE}/Admin Session.app"
BIN="${BASE}/bin"
QUEUE="${BASE}/UploadQueue"
RUNTIME="${BASE}/Runtime"
IPC="${BASE}/IPC"
STATE="${BASE}/State"
SRC="${BASE}/Source"
BUILD="${BASE}/Build"
DOMAIN="${ORG_PREFIX}.adminsession"

UPLOADER_LABEL="${DOMAIN}.uploader"
WATCHDOG_LABEL="${DOMAIN}.watchdog"
UPLOADER_PLIST="/Library/LaunchDaemons/${UPLOADER_LABEL}.plist"
WATCHDOG_PLIST="/Library/LaunchDaemons/${WATCHDOG_LABEL}.plist"
LOG="/var/log/adminsession-install.log"

log() { printf '%s %s\n' "$(/bin/date -u +%FT%TZ)" "$*" | /usr/bin/tee -a "$LOG"; }
fail() { log "ERROR: $*"; exit 1; }

[[ $EUID -eq 0 ]] || fail "Run from Jamf as root."
[[ "$(/usr/bin/sw_vers -productVersion | /usr/bin/cut -d. -f1)" -ge 13 ]] || fail "macOS 13 or later is required."
/usr/bin/xcrun --find swiftc >/dev/null 2>&1 || fail "Swift compiler not found. Install Xcode Command Line Tools or Xcode."
SWIFTC="$(/usr/bin/xcrun --find swiftc)"
SDK="$(/usr/bin/xcrun --sdk macosx --show-sdk-path 2>/dev/null)" || fail "macOS SDK not found."
[[ -d "$SDK/System/Library/Frameworks/ScreenCaptureKit.framework" ]] || fail "ScreenCaptureKit framework is missing from the active SDK."

log "Preparing directories."
/bin/rm -rf "$SRC" "$BUILD"
/bin/mkdir -p "$BIN" "$QUEUE" "$RUNTIME" "$IPC" "$STATE" "$SRC" "$BUILD"
/usr/sbin/chown -R root:wheel "$BASE"
/bin/chmod 700 "$BASE" "$QUEUE" "$RUNTIME" "$STATE"
/bin/chmod 733 "$IPC"
/bin/chmod 755 "$BIN" "$SRC" "$BUILD"

cat > "$SRC/AdminSession.swift" <<'SWIFT'
import AppKit
import AVFoundation
import CoreGraphics
import CoreMedia
import Foundation
import ScreenCaptureKit

private struct ManagedSettings {
    let domain: String
    let adminDuration: TimeInterval
    let maximumDuration: TimeInterval
    let segmentDuration: TimeInterval
    let fps: Int

    static func load(domain: String) -> ManagedSettings {
        let plist = "/Library/Managed Preferences/\(domain).plist"
        func int(_ key: String, _ fallback: Int) -> Int {
            guard let dictionary = NSDictionary(contentsOfFile: plist),
                  let value = dictionary[key] as? NSNumber else { return fallback }
            return value.intValue
        }
        return ManagedSettings(
            domain: domain,
            adminDuration: TimeInterval(int("AdminDurationSeconds", 900)),
            maximumDuration: TimeInterval(int("MaximumSessionSeconds", 1800)),
            segmentDuration: TimeInterval(int("SegmentDurationSeconds", 60)),
            fps: max(1, min(30, int("FramesPerSecond", 10)))
        )
    }
}

enum AppError: LocalizedError {
    case invalidArguments
    case externalDisplay
    case permissionMissing
    case displayMissing
    case recordingFailed(String)

    var errorDescription: String? {
        switch self {
        case .invalidArguments: return "The application was not started through the approved Self Service workflow."
        case .externalDisplay: return "Disconnect every external display and display adapter before continuing."
        case .permissionMissing: return "Screen Recording permission is required. Allow Admin Session in Privacy & Security and start again."
        case .displayMissing: return "The built-in display was not found."
        case .recordingFailed(let value): return "Recording failed: \(value)"
        }
    }
}

struct DisplayValidator {
    static func validate() throws {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success else { throw AppError.externalDisplay }
        var displays = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &displays, &count) == .success else { throw AppError.externalDisplay }
        let active = Array(displays.prefix(Int(count)))
        guard active.count == 1, let first = active.first, CGDisplayIsBuiltin(first) != 0 else {
            throw AppError.externalDisplay
        }
    }
}

@available(macOS 13.0, *)
final class Recorder: NSObject, SCStreamOutput {
    private var stream: SCStream?
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var began = false
    private let captureQueue = DispatchQueue(label: "adminsession.capture")
    private(set) var outputURL: URL?

    func start(outputURL: URL, fps: Int) async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let display = content.displays.first(where: { CGDisplayIsBuiltin($0.displayID) != 0 }) else {
            throw AppError.displayMissing
        }

        let assetWriter = try AVAssetWriter(outputURL: outputURL, fileType: .mp4)
        let pixels = max(1, display.width * display.height)
        let bitrate = max(2_000_000, min(10_000_000, pixels))

        let settings: [String: Any] = [
            AVVideoCodecKey: AVVideoCodecType.h264,
            AVVideoWidthKey: display.width,
            AVVideoHeightKey: display.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: bitrate,
                AVVideoExpectedSourceFrameRateKey: fps,
                AVVideoMaxKeyFrameIntervalKey: fps * 2,
                AVVideoProfileLevelKey: AVVideoProfileLevelH264MainAutoLevel
            ]
        ]

        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        writerInput.expectsMediaDataInRealTime = true
        guard assetWriter.canAdd(writerInput) else {
            throw AppError.recordingFailed("Unable to add the video encoder.")
        }
        assetWriter.add(writerInput)

        let configuration = SCStreamConfiguration()
        configuration.width = display.width
        configuration.height = display.height
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps))
        configuration.queueDepth = 5
        configuration.showsCursor = true
        configuration.capturesAudio = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA

        let filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: captureQueue)

        self.stream = stream
        self.writer = assetWriter
        self.input = writerInput
        self.outputURL = outputURL
        self.began = false

        guard assetWriter.startWriting() else {
            throw AppError.recordingFailed(assetWriter.error?.localizedDescription ?? "Unable to start writer.")
        }
        try await stream.startCapture()
    }

    func stop() async throws {
        if let stream { try await stream.stopCapture() }
        input?.markAsFinished()
        if let writer {
            await writer.finishWriting()
            if writer.status == .failed {
                throw AppError.recordingFailed(writer.error?.localizedDescription ?? "Unable to finalize recording.")
            }
        }
        stream = nil
        writer = nil
        input = nil
        outputURL = nil
        began = false
    }

    func stream(_ stream: SCStream,
                didOutputSampleBuffer sampleBuffer: CMSampleBuffer,
                of outputType: SCStreamOutputType) {
        guard outputType == .screen,
              CMSampleBufferDataIsReady(sampleBuffer),
              sampleBuffer.isValid,
              let writer,
              let input else { return }

        if !began {
            writer.startSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(sampleBuffer))
            began = true
        }

        if input.isReadyForMoreMediaData {
            _ = input.append(sampleBuffer)
        }
    }
}

@available(macOS 13.0, *)
@main
struct AdminSessionMain {
    static func alert(_ message: String, critical: Bool = false) {
        let alert = NSAlert()
        alert.messageText = "Temporary Administrator Session"
        alert.informativeText = message
        alert.alertStyle = critical ? .critical : .informational
        alert.runModal()
    }

    static func consent() -> Bool {
        let alert = NSAlert()
        alert.messageText = "Temporary administrator access"
        alert.informativeText = """
        Your built-in display will be recorded at 10 frames per second while this approved session is active.
        Audio is not recorded. External displays must remain disconnected.
        Administrator access ends after 15 minutes. The complete session is force-closed after 30 minutes.
        Recording segments are uploaded to the company SharePoint audit library.
        """
        alert.addButton(withTitle: "Agree and Start")
        alert.addButton(withTitle: "Cancel")
        return alert.runModal() == .alertFirstButtonReturn
    }

    static func touchReady(ipc: String, token: String) throws {
        let marker = URL(fileURLWithPath: ipc).appendingPathComponent("\(token).ready")
        try Data("ready".utf8).write(to: marker, options: .atomic)
    }

    static func touchFinished(ipc: String, token: String) {
        let marker = URL(fileURLWithPath: ipc).appendingPathComponent("\(token).finished")
        try? Data("finished".utf8).write(to: marker, options: .atomic)
    }

    static func main() async {
        NSApplication.shared.setActivationPolicy(.accessory)

        let args = CommandLine.arguments
        guard let tokenIndex = args.firstIndex(of: "--token"), tokenIndex + 1 < args.count,
              let domainIndex = args.firstIndex(of: "--domain"), domainIndex + 1 < args.count,
              let ipcIndex = args.firstIndex(of: "--ipc"), ipcIndex + 1 < args.count,
              let queueIndex = args.firstIndex(of: "--queue"), queueIndex + 1 < args.count,
              let sessionIndex = args.firstIndex(of: "--session"), sessionIndex + 1 < args.count
        else {
            alert(AppError.invalidArguments.localizedDescription, critical: true)
            return
        }

        let token = args[tokenIndex + 1]
        let domain = args[domainIndex + 1]
        let ipc = args[ipcIndex + 1]
        let queueRoot = URL(fileURLWithPath: args[queueIndex + 1], isDirectory: true)
        let sessionID = args[sessionIndex + 1]
        let settings = ManagedSettings.load(domain: domain)

        do {
            try DisplayValidator.validate()
            guard consent() else { return }

            guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                throw AppError.permissionMissing
            }

            let sessionDir = queueRoot.appendingPathComponent(sessionID, isDirectory: true)
            try FileManager.default.createDirectory(at: sessionDir, withIntermediateDirectories: true)

            let recorder = Recorder()
            let startedAt = Date()
            var segment = 1
            var externalDisplayDetected = false

            // Start first segment before telling root launcher to elevate.
            let firstURL = sessionDir.appendingPathComponent(String(format: "segment-%03d.mp4", segment))
            try await recorder.start(outputURL: firstURL, fps: settings.fps)
            try touchReady(ipc: ipc, token: token)

            while Date().timeIntervalSince(startedAt) < settings.maximumDuration {
                let segmentStart = Date()
                while Date().timeIntervalSince(segmentStart) < settings.segmentDuration &&
                      Date().timeIntervalSince(startedAt) < settings.maximumDuration {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    do { try DisplayValidator.validate() }
                    catch { externalDisplayDetected = true; break }
                }

                try await recorder.stop()
                if externalDisplayDetected { break }
                if Date().timeIntervalSince(startedAt) >= settings.maximumDuration { break }

                segment += 1
                let nextURL = sessionDir.appendingPathComponent(String(format: "segment-%03d.mp4", segment))
                try await recorder.start(outputURL: nextURL, fps: settings.fps)
            }

            touchFinished(ipc: ipc, token: token)

            if externalDisplayDetected {
                alert("An external display was detected. Recording and temporary administrator access were stopped.", critical: true)
            } else {
                alert("The session ended. Temporary administrator access was removed. Pending uploads will continue in the background.")
            }
        } catch {
            touchFinished(ipc: ipc, token: token)
            alert(error.localizedDescription, critical: true)
        }
    }
}
SWIFT

cat > "$SRC/AdminSessionUploader.swift" <<'SWIFT'
import Foundation

struct ManagedConfig {
    let tenantID: String
    let clientID: String
    let clientSecret: String
    let driveID: String
    let destinationFolder: String

    static func load(domain: String) throws -> ManagedConfig {
        let path = "/Library/Managed Preferences/\(domain).plist"
        guard let dictionary = NSDictionary(contentsOfFile: path) else {
            throw NSError(domain: "Config", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Managed configuration missing"])
        }
        func required(_ key: String) throws -> String {
            guard let value = dictionary[key] as? String, !value.isEmpty, !value.hasPrefix("REPLACE-") else {
                throw NSError(domain: "Config", code: 2,
                              userInfo: [NSLocalizedDescriptionKey: "Missing managed value: \(key)"])
            }
            return value
        }
        return ManagedConfig(
            tenantID: try required("TenantID"),
            clientID: try required("ClientID"),
            clientSecret: try required("ClientSecret"),
            driveID: try required("DriveID"),
            destinationFolder: try required("DestinationFolder")
        )
    }
}

func formEncode(_ value: String) -> String {
    value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
}

func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else {
        throw NSError(domain: "HTTP", code: -1,
                      userInfo: [NSLocalizedDescriptionKey: "Invalid HTTP response"])
    }
    return (data, http)
}

func acquireToken(_ config: ManagedConfig) async throws -> String {
    let body = [
        "client_id=\(formEncode(config.clientID))",
        "client_secret=\(formEncode(config.clientSecret))",
        "scope=\(formEncode("https://graph.microsoft.com/.default"))",
        "grant_type=client_credentials"
    ].joined(separator: "&")

    var request = URLRequest(url: URL(string:
        "https://login.microsoftonline.com/\(config.tenantID)/oauth2/v2.0/token")!)
    request.httpMethod = "POST"
    request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(body.utf8)

    let (data, http) = try await send(request)
    guard (200..<300).contains(http.statusCode),
          let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let token = json["access_token"] as? String else {
        throw NSError(domain: "OAuth", code: http.statusCode,
                      userInfo: [NSLocalizedDescriptionKey: String(data: data, encoding: .utf8) ?? "Token request failed"])
    }
    return token
}

func createUploadSession(file: URL, config: ManagedConfig, token: String) async throws -> URL {
    let folder = config.destinationFolder.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    let path = "\(folder)/\(file.lastPathComponent)"
        .addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? file.lastPathComponent

    var request = URLRequest(url: URL(string:
        "https://graph.microsoft.com/v1.0/drives/\(config.driveID)/root:/\(path):/createUploadSession")!)
    request.httpMethod = "POST"
    request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = Data(#"{"item":{"@microsoft.graph.conflictBehavior":"rename"}}"#.utf8)

    let (data, http) = try await send(request)
    guard (200..<300).contains(http.statusCode),
          let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
          let value = json["uploadUrl"] as? String,
          let url = URL(string: value) else {
        throw NSError(domain: "Graph", code: http.statusCode,
                      userInfo: [NSLocalizedDescriptionKey: String(data: data, encoding: .utf8) ?? "Upload session failed"])
    }
    return url
}

func upload(file: URL, config: ManagedConfig, token: String) async throws -> String {
    let uploadURL = try await createUploadSession(file: file, config: config, token: token)
    let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
    let total = (attributes[.size] as? NSNumber)?.intValue ?? 0
    guard total > 0 else {
        throw NSError(domain: "File", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Recording segment is empty"])
    }

    let chunk = 10 * 320 * 1024
    let handle = try FileHandle(forReadingFrom: file)
    defer { try? handle.close() }

    var offset = 0
    while offset < total {
        try handle.seek(toOffset: UInt64(offset))
        guard let data = try handle.read(upToCount: min(chunk, total - offset)), !data.isEmpty else {
            throw NSError(domain: "File", code: 2,
                          userInfo: [NSLocalizedDescriptionKey: "Unexpected end of recording file"])
        }

        let end = offset + data.count - 1
        var request = URLRequest(url: uploadURL)
        request.httpMethod = "PUT"
        request.setValue("\(data.count)", forHTTPHeaderField: "Content-Length")
        request.setValue("bytes \(offset)-\(end)/\(total)", forHTTPHeaderField: "Content-Range")
        request.httpBody = data

        var attempt = 0
        while true {
            do {
                let (responseData, http) = try await send(request)
                if http.statusCode == 200 || http.statusCode == 201 {
                    let json = try JSONSerialization.jsonObject(with: responseData) as? [String: Any]
                    return json?["id"] as? String ?? "completed"
                }
                if http.statusCode == 202 { break }
                if [408, 429, 500, 502, 503, 504].contains(http.statusCode) {
                    attempt += 1
                    let retryAfter = Int(http.value(forHTTPHeaderField: "Retry-After") ?? "") ??
                        min(300, 5 * (1 << min(attempt, 6)))
                    try await Task.sleep(nanoseconds: UInt64(retryAfter) * 1_000_000_000)
                    continue
                }
                throw NSError(domain: "Graph", code: http.statusCode,
                              userInfo: [NSLocalizedDescriptionKey: String(data: responseData, encoding: .utf8) ?? "Upload failed"])
            } catch {
                attempt += 1
                if attempt > 8 { throw error }
                let wait = min(300, 5 * (1 << min(attempt, 6)))
                try await Task.sleep(nanoseconds: UInt64(wait) * 1_000_000_000)
            }
        }
        offset = end + 1
    }

    throw NSError(domain: "Graph", code: -2,
                  userInfo: [NSLocalizedDescriptionKey: "Upload did not complete"])
}

@main
struct UploaderMain {
    static func main() async {
        let arguments = CommandLine.arguments
        guard let domainIndex = arguments.firstIndex(of: "--domain"),
              domainIndex + 1 < arguments.count,
              let queueIndex = arguments.firstIndex(of: "--queue"),
              queueIndex + 1 < arguments.count,
              let stateIndex = arguments.firstIndex(of: "--state"),
              stateIndex + 1 < arguments.count else { return }

        let domain = arguments[domainIndex + 1]
        let queue = URL(fileURLWithPath: arguments[queueIndex + 1], isDirectory: true)
        let state = URL(fileURLWithPath: arguments[stateIndex + 1], isDirectory: true)

        do {
            let config = try ManagedConfig.load(domain: domain)
            let enumerator = FileManager.default.enumerator(at: queue,
                                                            includingPropertiesForKeys: [.isRegularFileKey])
            let files = (enumerator?.allObjects as? [URL] ?? [])
                .filter { $0.pathExtension.lowercased() == "mp4" }
                .sorted { $0.path < $1.path }

            for file in files {
                do {
                    let token = try await acquireToken(config)
                    let itemID = try await upload(file: file, config: config, token: token)
                    try FileManager.default.removeItem(at: file)
                    try Data(ISO8601DateFormatter().string(from: Date()).utf8)
                        .write(to: state.appendingPathComponent("last-upload-date"), options: .atomic)
                    try Data(itemID.utf8)
                        .write(to: state.appendingPathComponent("last-upload-item-id"), options: .atomic)
                    try? FileManager.default.removeItem(at: state.appendingPathComponent("last-upload-error"))
                } catch {
                    try? Data(error.localizedDescription.utf8)
                        .write(to: state.appendingPathComponent("last-upload-error"), options: .atomic)
                }
            }
        } catch {
            try? Data(error.localizedDescription.utf8)
                .write(to: state.appendingPathComponent("last-upload-error"), options: .atomic)
        }
    }
}
SWIFT

log "Compiling Swift application."
"$SWIFTC" \
  -sdk "$SDK" \
  -target "$(uname -m)-apple-macos13.0" \
  -parse-as-library \
  -O \
  -framework AppKit \
  -framework AVFoundation \
  -framework ScreenCaptureKit \
  -framework CoreGraphics \
  -framework CoreMedia \
  "$SRC/AdminSession.swift" \
  -o "$BUILD/AdminSession"

log "Compiling uploader."
"$SWIFTC" \
  -sdk "$SDK" \
  -target "$(uname -m)-apple-macos13.0" \
  -parse-as-library \
  -O \
  "$SRC/AdminSessionUploader.swift" \
  -o "$BUILD/AdminSessionUploader"

log "Creating app bundle."
/bin/rm -rf "$APP"
/bin/mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
/bin/cp "$BUILD/AdminSession" "$APP/Contents/MacOS/AdminSession"

cat > "$APP/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
 "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>AdminSession</string>
  <key>CFBundleIdentifier</key><string>${DOMAIN}</string>
  <key>CFBundleName</key><string>Admin Session</string>
  <key>CFBundleDisplayName</key><string>Admin Session</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleIconFile</key><string>AdminSession</string>
  <key>NSScreenCaptureUsageDescription</key>
  <string>The built-in display is recorded during approved temporary administrator sessions for security auditing.</string>
</dict>
</plist>
EOF

log "Generating SVG application icon."
ICONWORK="$BUILD/icon"
ICONSET="$ICONWORK/AdminSession.iconset"
/bin/mkdir -p "$ICONSET" "$ICONWORK/preview"

cat > "$ICONWORK/AdminSession.svg" <<'SVG'
<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" viewBox="0 0 1024 1024">
  <defs>
    <linearGradient id="bg" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#0d2340"/>
      <stop offset="1" stop-color="#071426"/>
    </linearGradient>
    <linearGradient id="ring" x1="0" y1="0" x2="1" y2="1">
      <stop offset="0" stop-color="#3387f4"/>
      <stop offset="0.62" stop-color="#7ea6d8"/>
      <stop offset="1" stop-color="#74b84e"/>
    </linearGradient>
  </defs>
  <rect x="48" y="48" width="928" height="928" rx="210" fill="url(#bg)"/>
  <circle cx="512" cy="512" r="350" fill="none" stroke="url(#ring)" stroke-width="54"
          stroke-linecap="round" stroke-dasharray="1850 350" transform="rotate(-115 512 512)"/>
  <path d="M512 245 L715 340 V520 C715 674 625 778 512 830
           C399 778 309 674 309 520 V340 Z"
        fill="#173665" stroke="#dce4ee" stroke-width="34" stroke-linejoin="round"/>
  <rect x="390" y="405" width="245" height="160" rx="24"
        fill="#10294d" stroke="#eef3f8" stroke-width="25"/>
  <rect x="470" y="565" width="84" height="55" rx="10" fill="#eef3f8"/>
  <rect x="430" y="615" width="165" height="24" rx="12" fill="#eef3f8"/>
  <circle cx="430" cy="447" r="25" fill="#ff3b30"/>
  <rect x="570" y="585" width="180" height="150" rx="28"
        fill="#e7edf4" stroke="#c2ccd8" stroke-width="10"/>
  <path d="M615 590 V548 C615 493 655 455 705 455
           C755 455 795 493 795 548 V590"
        fill="none" stroke="#e7edf4" stroke-width="34" stroke-linecap="round"/>
  <circle cx="660" cy="650" r="20" fill="#10294d"/>
  <rect x="651" y="662" width="18" height="36" rx="9" fill="#10294d"/>
  <circle cx="785" cy="255" r="102" fill="#10294d" stroke="#eef3f8" stroke-width="20"/>
  <line x1="785" y1="255" x2="842" y2="205" stroke="#eef3f8" stroke-width="18" stroke-linecap="round"/>
  <circle cx="785" cy="255" r="14" fill="#eef3f8"/>
  <text x="770" y="350" font-family="-apple-system,BlinkMacSystemFont,Helvetica,Arial,sans-serif"
        font-size="90" font-weight="700" fill="#eef3f8">30</text>
</svg>
SVG

/usr/bin/qlmanage -t -s 1024 -o "$ICONWORK/preview" "$ICONWORK/AdminSession.svg" >/dev/null 2>&1 \
  || fail "SVG rasterization failed."
SOURCE_PNG="$(/usr/bin/find "$ICONWORK/preview" -type f -name '*.png' | /usr/bin/head -1)"
[[ -f "$SOURCE_PNG" ]] || fail "SVG-to-PNG output missing."

for spec in \
  "16 icon_16x16.png" \
  "32 icon_16x16@2x.png" \
  "32 icon_32x32.png" \
  "64 icon_32x32@2x.png" \
  "128 icon_128x128.png" \
  "256 icon_128x128@2x.png" \
  "256 icon_256x256.png" \
  "512 icon_256x256@2x.png" \
  "512 icon_512x512.png" \
  "1024 icon_512x512@2x.png"; do
  size="${spec%% *}"
  name="${spec#* }"
  /usr/bin/sips -z "$size" "$size" "$SOURCE_PNG" --out "$ICONSET/$name" >/dev/null
done

/usr/bin/iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AdminSession.icns" \
  || fail "ICNS generation failed."

log "Installing uploader."
/bin/cp "$BUILD/AdminSessionUploader" "$BIN/AdminSessionUploader"
/bin/chmod 755 "$BIN/AdminSessionUploader"

cat > "$BIN/adminsession-watchdog.sh" <<'WATCHDOG'
#!/bin/zsh
set -u
ORG_PREFIX="${1:-com.company}"
BASE="/Library/Application Support/AdminSession"
RUNTIME="$BASE/Runtime"
IPC="$BASE/IPC"

while true; do
  now="$(date +%s)"
  for marker in "$RUNTIME"/*.plist(N); do
    user="$(/usr/bin/defaults read "$marker" User 2>/dev/null || true)"
    adminDeadline="$(/usr/bin/defaults read "$marker" AdminDeadline 2>/dev/null | cut -d. -f1 || true)"
    hardDeadline="$(/usr/bin/defaults read "$marker" HardDeadline 2>/dev/null | cut -d. -f1 || true)"
    pid="$(/usr/bin/defaults read "$marker" AppPID 2>/dev/null || true)"
    token="$(/usr/bin/defaults read "$marker" Token 2>/dev/null || true)"

    if [[ -n "$user" && "$adminDeadline" == <-> && "$now" -ge "$adminDeadline" ]]; then
      /usr/sbin/dseditgroup -o edit -d "$user" -t user admin >/dev/null 2>&1 || true
    fi

    if [[ -n "$token" && -f "$IPC/$token.finished" ]]; then
      [[ -n "$user" ]] && /usr/sbin/dseditgroup -o edit -d "$user" -t user admin >/dev/null 2>&1 || true
      /bin/rm -f "$marker" "$IPC/$token.finished" "$IPC/$token.ready"
      /bin/launchctl kickstart -k "system/${ORG_PREFIX}.adminsession.uploader" >/dev/null 2>&1 || true
      continue
    fi

    if [[ "$hardDeadline" == <-> && "$now" -ge "$hardDeadline" ]]; then
      [[ "$pid" == <-> ]] && /bin/kill -TERM "$pid" 2>/dev/null || true
      /bin/sleep 2
      [[ "$pid" == <-> ]] && /bin/kill -KILL "$pid" 2>/dev/null || true
      [[ -n "$user" ]] && /usr/sbin/dseditgroup -o edit -d "$user" -t user admin >/dev/null 2>&1 || true
      /bin/rm -f "$marker" "$IPC/$token.finished" "$IPC/$token.ready"
      /bin/launchctl kickstart -k "system/${ORG_PREFIX}.adminsession.uploader" >/dev/null 2>&1 || true
    fi
  done
  /bin/sleep 5
done
WATCHDOG
/bin/chmod 755 "$BIN/adminsession-watchdog.sh"

cat > "$BIN/request-admin-session.sh" <<EOF
#!/bin/zsh
set -euo pipefail

BASE="${BASE}"
APP="${APP}"
IPC="${IPC}"
RUNTIME="${RUNTIME}"
QUEUE="${QUEUE}"
DOMAIN="${DOMAIN}"
UPLOADER_LABEL="${UPLOADER_LABEL}"

consoleUser="\$(/usr/bin/stat -f '%Su' /dev/console)"
[[ "\$consoleUser" != "root" && "\$consoleUser" != "loginwindow" ]] || {
  echo "No eligible logged-in user."
  exit 1
}

if /usr/bin/id -Gn "\$consoleUser" | /usr/bin/grep -qw admin; then
  echo "The logged-in user is already an administrator."
  exit 1
fi

uid="\$(/usr/bin/id -u "\$consoleUser")"
token="\$(/usr/bin/uuidgen)"
sessionID="\$(/usr/bin/uuidgen)"
ready="\$IPC/\$token.ready"
finished="\$IPC/\$token.finished"
marker="\$RUNTIME/\$sessionID.plist"

rm -f "\$ready" "\$finished"

# The app records first and then creates the ready marker.
# Start through launchctl so ScreenCaptureKit runs in the GUI user session.
/bin/launchctl asuser "\$uid" /usr/bin/sudo -u "\$consoleUser" \
  "\$APP/Contents/MacOS/AdminSession" \
  --token "\$token" \
  --domain "\$DOMAIN" \
  --ipc "\$IPC" \
  --queue "\$QUEUE" \
  --session "\$sessionID" &

appPID=\$!

for _ in {1..120}; do
  [[ -f "\$ready" ]] && break
  /bin/kill -0 "\$appPID" 2>/dev/null || {
    echo "Admin Session exited before recording was ready."
    exit 1
  }
  /bin/sleep 1
done

[[ -f "\$ready" ]] || {
  /bin/kill -TERM "\$appPID" 2>/dev/null || true
  echo "Recording did not become ready within 120 seconds."
  exit 1
}

now="\$(/bin/date +%s)"
adminDeadline="\$((now + 900))"
hardDeadline="\$((now + 1800))"

/usr/bin/defaults write "\$marker" User "\$consoleUser"
/usr/bin/defaults write "\$marker" Token "\$token"
/usr/bin/defaults write "\$marker" AppPID -int "\$appPID"
/usr/bin/defaults write "\$marker" AdminDeadline -int "\$adminDeadline"
/usr/bin/defaults write "\$marker" HardDeadline -int "\$hardDeadline"
/bin/chmod 600 "\$marker"

/usr/sbin/dseditgroup -o edit -a "\$consoleUser" -t user admin
/bin/launchctl kickstart -k "system/${WATCHDOG_LABEL}" >/dev/null 2>&1 || true
/bin/launchctl kickstart -k "system/\$UPLOADER_LABEL" >/dev/null 2>&1 || true

echo "Temporary administrator access granted for 15 minutes."
exit 0
EOF
/bin/chmod 755 "$BIN/request-admin-session.sh"

cat > "$UPLOADER_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
 "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>${UPLOADER_LABEL}</string>
<key>ProgramArguments</key><array>
<string>${BIN}/AdminSessionUploader</string>
<string>--domain</string><string>${DOMAIN}</string>
<string>--queue</string><string>${QUEUE}</string>
<string>--state</string><string>${STATE}</string>
</array>
<key>RunAtLoad</key><true/>
<key>StartInterval</key><integer>300</integer>
<key>ProcessType</key><string>Background</string>
<key>StandardOutPath</key><string>/var/log/adminsession-uploader.log</string>
<key>StandardErrorPath</key><string>/var/log/adminsession-uploader.log</string>
</dict></plist>
EOF

cat > "$WATCHDOG_PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
 "https://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>Label</key><string>${WATCHDOG_LABEL}</string>
<key>ProgramArguments</key><array>
<string>${BIN}/adminsession-watchdog.sh</string>
<string>${ORG_PREFIX}</string>
</array>
<key>RunAtLoad</key><true/>
<key>KeepAlive</key><true/>
<key>ProcessType</key><string>Background</string>
<key>StandardOutPath</key><string>/var/log/adminsession-watchdog.log</string>
<key>StandardErrorPath</key><string>/var/log/adminsession-watchdog.log</string>
</dict></plist>
EOF

/usr/sbin/chown root:wheel "$UPLOADER_PLIST" "$WATCHDOG_PLIST" "$BIN/"*
/bin/chmod 644 "$UPLOADER_PLIST" "$WATCHDOG_PLIST"
/usr/bin/plutil -lint "$UPLOADER_PLIST" "$WATCHDOG_PLIST" >/dev/null

log "Signing locally."
/usr/bin/codesign --force --deep --sign "$SIGN_IDENTITY" "$APP"
/usr/bin/codesign --force --sign "$SIGN_IDENTITY" "$BIN/AdminSessionUploader"
/usr/bin/codesign --verify --deep --strict "$APP"

cat > "$BASE/Jamf-EA-Health.sh" <<EOF
#!/bin/zsh
app="${APP}"
health="Missing"
version="None"
uploader="Stopped"
watchdog="Stopped"
[[ -d "\$app" ]] && {
  health="Installed"
  version="\$(/usr/bin/defaults read "\$app/Contents/Info" CFBundleShortVersionString 2>/dev/null || echo Unknown)"
}
/bin/launchctl print system/${UPLOADER_LABEL} >/dev/null 2>&1 && uploader="Running"
/bin/launchctl print system/${WATCHDOG_LABEL} >/dev/null 2>&1 && watchdog="Running"
echo "<result>Status=\$health; Version=\$version; Uploader=\$uploader; Watchdog=\$watchdog</result>"
EOF

cat > "$BASE/Jamf-EA-PendingUploads.sh" <<EOF
#!/bin/zsh
queue="${QUEUE}"
count=0
size=0
oldest="None"
if [[ -d "\$queue" ]]; then
  count="\$(/usr/bin/find "\$queue" -type f -name '*.mp4' | /usr/bin/wc -l | /usr/bin/xargs)"
  size="\$(/usr/bin/find "\$queue" -type f -name '*.mp4' -exec stat -f '%z' {} + 2>/dev/null |
    /usr/bin/awk '{s+=\$1} END {printf "%.1f", s/1048576}')"
  first="\$(/usr/bin/find "\$queue" -type f -name '*.mp4' -print0 2>/dev/null |
    /usr/bin/xargs -0 stat -f '%m %N' 2>/dev/null | /usr/bin/sort -n | /usr/bin/head -1)"
  [[ -n "\$first" ]] && oldest="\$(/bin/date -r "\${first%% *}" '+%Y-%m-%d %H:%M:%S')"
fi
echo "<result>Pending=\$count; SizeMB=\$size; Oldest=\$oldest</result>"
EOF

cat > "$BASE/Jamf-EA-LastUpload.sh" <<EOF
#!/bin/zsh
state="${STATE}"
last="Never"
item="None"
error="None"
[[ -f "\$state/last-upload-date" ]] && last="\$(cat "\$state/last-upload-date")"
[[ -f "\$state/last-upload-item-id" ]] && item="\$(cat "\$state/last-upload-item-id")"
[[ -f "\$state/last-upload-error" ]] && error="\$(tr '\n' ' ' < "\$state/last-upload-error" | cut -c1-250)"
echo "<result>LastSuccess=\$last; ItemID=\$item; LastError=\$error</result>"
EOF

/bin/chmod 755 "$BASE"/Jamf-EA-*.sh
/usr/sbin/chown root:wheel "$BASE"/Jamf-EA-*.sh

/bin/launchctl bootout "system/${UPLOADER_LABEL}" 2>/dev/null || true
/bin/launchctl bootout "system/${WATCHDOG_LABEL}" 2>/dev/null || true
/bin/launchctl bootstrap system "$UPLOADER_PLIST"
/bin/launchctl bootstrap system "$WATCHDOG_PLIST"
/bin/launchctl kickstart -k "system/${UPLOADER_LABEL}"
/bin/launchctl kickstart -k "system/${WATCHDOG_LABEL}"

# Remove source/build material after successful installation.
# Set KEEP_SOURCE=1 near the top during development if required.
/bin/rm -rf "$SRC" "$BUILD"

log "Installation completed."
log "Create a Jamf Self Service policy that runs: ${BIN}/request-admin-session.sh"
log "Deploy managed preferences for domain: ${DOMAIN}"
exit 0
