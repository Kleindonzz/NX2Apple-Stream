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
