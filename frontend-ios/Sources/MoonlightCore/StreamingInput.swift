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

    public init() {}

    /// One-line state summary for the controller runtime log.
    public var logSummary: String {
        let buttons = Self.buttonNames(for: buttonFlags)
        return "buttons=\(buttons.isEmpty ? "none" : buttons.joined(separator: "+")) "
            + "flags=\(buttonFlags) lt=\(leftTrigger) rt=\(rightTrigger) "
            + "ls=\(leftStickX),\(leftStickY) rs=\(rightStickX),\(rightStickY) "
            + "mask=\(activeGamepadMask) number=\(controllerNumber)"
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
    }
}

/// Keyboard fallback for hosts with no virtual gamepad: Sunshine on macOS
/// cannot create one without the separately licensed Virtual HID Broker,
/// so controller packets arrive and nothing on the Mac moves (device
/// report: phone Pro Controller recognized, launcher uncontrollable).
/// Keyboard input does work on macOS Sunshine (CoreGraphics), so the
/// session also maps pad state to Win32 virtual keys the launcher
/// navigates with. The real controller event is still sent for hosts
/// that do have a virtual pad. Only keys the launcher library itself
/// consumes are mapped: Escape is macOS's own exit-full-screen key and
/// the system takes it before the launcher sees it (device report: B
/// dropped the Mac out of full screen instead of going back in the
/// library), and Space/Tab act on whatever the system has focused, so
/// B/Back send Backspace (no system action, the library treats it as
/// back) and X/Y send nothing.
public enum StreamingControllerKeyboard {
    /// Win32 VK codes currently held for this pad state.
    public static func heldKeys(_ state: StreamingControllerState) -> Set<Int16> {
        var keys: Set<Int16> = []
        let flags = state.buttonFlags
        let stick: Int16 = 16000
        if flags & StreamingControllerState.Button.left != 0 || state.leftStickX < -stick { keys.insert(0x25) }
        if flags & StreamingControllerState.Button.up != 0 || state.leftStickY > stick { keys.insert(0x26) }
        if flags & StreamingControllerState.Button.right != 0 || state.leftStickX > stick { keys.insert(0x27) }
        if flags & StreamingControllerState.Button.down != 0 || state.leftStickY < -stick { keys.insert(0x28) }
        if flags & StreamingControllerState.Button.a != 0 || flags & StreamingControllerState.Button.start != 0 { keys.insert(0x0D) }
        if flags & StreamingControllerState.Button.b != 0 || flags & StreamingControllerState.Button.back != 0 { keys.insert(0x08) }
        return keys
    }
}
