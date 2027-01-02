import Foundation

/// One controller's state, shaped for moonlight-common-c's `LiSendMultiControllerEvent`.
/// Button flags use the Limelight.h values (A_FLAG 0x1000, B_FLAG 0x2000, LB_FLAG 0x0100,
/// RB_FLAG 0x0200, and so on); ShellControllers maps GameController input into this.
public struct StreamingControllerState: Equatable, Sendable {
    public var controllerNumber: UInt8 = 0
    public var activeGamepadMask: UInt16 = 1
    public var buttonFlags: Int32 = 0
    public var leftTrigger: UInt8 = 0
    public var rightTrigger: UInt8 = 0
    public var leftStickX: Int16 = 0
    public var leftStickY: Int16 = 0
    public var rightStickX: Int16 = 0
    public var rightStickY: Int16 = 0
    /// Face buttons send by printed label by default (GameController's
    /// buttonA is the printed A on Nintendo and Xbox alike), matching
    /// moonlight-ios: its swapABXYButtons is a manual setting, off by
    /// default, never applied automatically for Nintendo pads. The
    /// settings switch turns this on to swap A<->B and X<->Y once into
    /// Xbox positions for a host/game that reads by position; it must
    /// never stack with a host-side position mapping (double swap).
    /// `buttonFlags` itself stays label-based, so the keyboard fallback
    /// and logs keep naming the button the player pressed.
    public var swapABXY: Bool = false
    /// Limelight controller type (LI_CTYPE_*): unknown 0, Xbox 1, PS 2.
    /// Nintendo pads report unknown, exactly like moonlight-ios
    /// ControllerArrival, which only recognises Xbox/PlayStation and
    /// never sends LI_CTYPE_NINTENDO.
    public var controllerType: UInt8 = 0
    /// LI_CCAP_* capabilities actually implemented: analog triggers
    /// only. Rumble/gyro/battery are not claimed until their callbacks
    /// and events exist (moonlight-ios claims only what it wires).
    public var capabilities: UInt16 = 0x01
    /// Buttons this pad physically has (Limelight flags), for arrival.
    public var supportedButtonFlags: Int32 = Button.allStandard

    public static func controllerType(productCategory: String,
                                      vendorName: String? = nil) -> UInt8 {
        let text = (productCategory + " " + (vendorName ?? "")).lowercased()
        if text.contains("xbox") { return 1 }
        if text.contains("dualshock") || text.contains("dualsense")
            || text.contains("playstation") || text.contains("sony") { return 2 }
        return 0
    }

    /// Button flags as sent to the host (positional, see `swapABXY`).
    public var wireButtonFlags: Int32 {
        guard swapABXY else { return buttonFlags }
        var flags = buttonFlags & ~(Button.a | Button.b | Button.x | Button.y)
        if buttonFlags & Button.a != 0 { flags |= Button.b }
        if buttonFlags & Button.b != 0 { flags |= Button.a }
        if buttonFlags & Button.x != 0 { flags |= Button.y }
        if buttonFlags & Button.y != 0 { flags |= Button.x }
        return flags
    }

    /// Nintendo-layout pads (Pro Controller, Joy-Con) report face
    /// buttons by printed label; Xbox/PlayStation pads already match
    /// the positional Limelight flags. Matched on GameController's
    /// productCategory / vendorName, like the Mac launcher's family
    /// detection.
    public static func isNintendoLayout(productCategory: String,
                                        vendorName: String? = nil) -> Bool {
        let text = (productCategory + " " + (vendorName ?? "")).lowercased()
        return text.contains("nintendo") || text.contains("switch pro")
            || text.contains("joy-con") || text.contains("joycon")
    }

    public init() {}

    /// One-line state summary for the controller runtime log.
    public var logSummary: String {
        let buttons = Self.buttonNames(for: buttonFlags)
        return "buttons=\(buttons.isEmpty ? "none" : buttons.joined(separator: "+")) "
            + "flags=\(buttonFlags) lt=\(leftTrigger) rt=\(rightTrigger) "
            + "ls=\(leftStickX),\(leftStickY) rs=\(rightStickX),\(rightStickY) "
            + "mask=\(activeGamepadMask) number=\(controllerNumber) swapABXY=\(swapABXY) "
            + "type=\(controllerType) caps=\(capabilities)"
    }

    /// Names of the buttons set in a Limelight button-flag mask, for logs.
    public static func buttonNames(for flags: Int32) -> [String] {
        let table: [(Int32, String)] = [
            (Button.a, "A"), (Button.b, "B"), (Button.x, "X"), (Button.y, "Y"),
            (Button.leftBumper, "LB"), (Button.rightBumper, "RB"),
            (Button.leftStick, "LS"), (Button.rightStick, "RS"),
            (Button.back, "Back"), (Button.start, "Start"),
            (Button.up, "Up"), (Button.down, "Down"),
            (Button.left, "Left"), (Button.right, "Right"),
            (Button.special, "Home"), (Button.misc, "Share"),
        ]
        return table.compactMap { flags & $0.0 != 0 ? $0.1 : nil }
    }

    public enum Button {
        public static let a: Int32 = 0x1000
        public static let b: Int32 = 0x2000
        public static let x: Int32 = 0x4000
        public static let y: Int32 = 0x8000
        public static let leftBumper: Int32 = 0x0100
        public static let rightBumper: Int32 = 0x0200
        public static let leftStick: Int32 = 0x0040
        public static let rightStick: Int32 = 0x0080
        public static let back: Int32 = 0x0020
        public static let start: Int32 = 0x0010
        public static let up: Int32 = 0x0001
        public static let down: Int32 = 0x0002
        public static let left: Int32 = 0x0004
        public static let right: Int32 = 0x0008
        public static let special: Int32 = 0x0400
        public static let misc: Int32 = 0x200000
        public static let allStandard: Int32 =
            a | b | x | y | leftBumper | rightBumper | leftStick | rightStick
            | back | start | up | down | left | right
    }
}

/// Keyboard fallback for hosts with no virtual gamepad: Sunshine on macOS
/// cannot create one without the separately licensed Virtual HID Broker,
/// so controller packets arrive and nothing on the Mac moves (device
/// report: phone Pro Controller recognized, launcher uncontrollable).
/// Keyboard input does work on macOS Sunshine (CoreGraphics), so the
/// session also maps pad state to Win32 virtual keys. The real
/// controller event is still sent for hosts that do have a virtual pad.
///
/// The table is the engine's own default keyboard layout (input_map.h
/// key_map_default, mirrored in the Mac launcher's Controls sheet), so
/// the same keys drive a running game: left stick WASD, D-pad arrows,
/// A/B/X/Y on J/K/U/I, L/R on Q/E, ZL/ZR on Z/C, Plus Return, Minus
/// Tab, stick clicks F/G. The earlier table sent only library keys
/// (arrows, Return, Backspace), so in a game A/B/X/Y, shoulders,
/// triggers and stick clicks sent nothing or the wrong key and only
/// the right stick (mouse view) moved (device report 2026-12-31).
/// The launcher library accepts WASD/J/K as navigation/confirm/back
/// alongside arrows/Return/Backspace, so no key has to serve both.
/// Back also sends Backspace: Tab is the game's Minus and has a system
/// focus action in the library, Backspace has none and is back there.
/// Face buttons arrive by label from GameController (buttonA is the
/// printed A on Nintendo and Xbox alike), so A here is the printed A.
/// The right stick has no engine key (it is the mouse view) and sends
/// nothing here.
public enum StreamingControllerKeyboard {
    /// Win32 VK codes currently held for this pad state.
    public static func heldKeys(_ state: StreamingControllerState) -> Set<Int16> {
        var keys: Set<Int16> = []
        let flags = state.buttonFlags
        let stick: Int16 = 16000
        // Left stick: WASD. D-pad: arrows.
        if state.leftStickX < -stick { keys.insert(0x41) }
        if state.leftStickY > stick { keys.insert(0x57) }
        if state.leftStickX > stick { keys.insert(0x44) }
        if state.leftStickY < -stick { keys.insert(0x53) }
        if flags & StreamingControllerState.Button.left != 0 { keys.insert(0x25) }
        if flags & StreamingControllerState.Button.up != 0 { keys.insert(0x26) }
        if flags & StreamingControllerState.Button.right != 0 { keys.insert(0x27) }
        if flags & StreamingControllerState.Button.down != 0 { keys.insert(0x28) }
        // Face buttons J/K/U/I, shoulders Q/E, triggers Z/C.
        if flags & StreamingControllerState.Button.a != 0 { keys.insert(0x4A) }
        if flags & StreamingControllerState.Button.b != 0 { keys.insert(0x4B) }
        if flags & StreamingControllerState.Button.x != 0 { keys.insert(0x55) }
        if flags & StreamingControllerState.Button.y != 0 { keys.insert(0x49) }
        if flags & StreamingControllerState.Button.leftBumper != 0 { keys.insert(0x51) }
        if flags & StreamingControllerState.Button.rightBumper != 0 { keys.insert(0x45) }
        if state.leftTrigger > 64 { keys.insert(0x5A) }
        if state.rightTrigger > 64 { keys.insert(0x43) }
        // Plus Return, Minus Tab (plus Backspace for library back),
        // stick clicks F/G.
        if flags & StreamingControllerState.Button.start != 0 { keys.insert(0x0D) }
        if flags & StreamingControllerState.Button.back != 0 { keys.formUnion([0x09, 0x08]) }
        if flags & StreamingControllerState.Button.leftStick != 0 { keys.insert(0x46) }
        if flags & StreamingControllerState.Button.rightStick != 0 { keys.insert(0x47) }
        return keys
    }

    /// D-pad arrows repeat while held, like a real keyboard. A synthetic
    /// key-down posted by the host gets no HID auto-repeat, so without
    /// this holding the D-pad moved the launcher focus exactly one cell
    /// and then nothing, which read as "the pad does not control the
    /// launcher". Only arrows repeat: WASD is held movement in a game
    /// and pulsing it would stutter, and face/Plus/Minus keys must not
    /// re-fire (holding A must not launch repeatedly, holding B must
    /// not back out repeatedly).
    public static let repeatableKeys: Set<Int16> = [0x25, 0x26, 0x27, 0x28]
}

/// Repeat schedule for the keyboard fallback, pure so it is unit-tested
/// without a live connection. The session feeds it the confirmed held
/// set on every poll (about 60 Hz) with the current time; it answers
/// which keys to pulse (up then down) so the host monitor sees a fresh
/// key-down.
public struct StreamingKeyboardRepeater: Equatable, Sendable {
    public var initialDelay: TimeInterval = 0.45
    public var repeatInterval: TimeInterval = 0.16
    private var heldSince: [Int16: TimeInterval] = [:]
    private var lastPulse: [Int16: TimeInterval] = [:]

    public init() {}

    /// Keys due a repeat pulse at `now` (seconds, any monotonic clock).
    /// Newly held keys start their clock here and do not pulse; released
    /// keys are forgotten, so re-pressing restarts the initial delay.
    public mutating func pulses(held: Set<Int16>, now: TimeInterval) -> Set<Int16> {
        let repeatable = held.intersection(StreamingControllerKeyboard.repeatableKeys)
        heldSince = heldSince.filter { repeatable.contains($0.key) }
        lastPulse = lastPulse.filter { repeatable.contains($0.key) }
        var due: Set<Int16> = []
        for key in repeatable {
            guard let since = heldSince[key] else {
                heldSince[key] = now
                continue
            }
            let last = lastPulse[key] ?? since
            let wait = lastPulse[key] == nil ? initialDelay : repeatInterval
            if now - last >= wait {
                due.insert(key)
                lastPulse[key] = now
            }
        }
        return due
    }

    public mutating func reset() {
        heldSince = [:]
        lastPulse = [:]
    }
}
