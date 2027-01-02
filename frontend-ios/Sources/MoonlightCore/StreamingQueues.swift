import Foundation

/// Backpressure policy for the stream's video queue.
///
/// The C core already bounds its own decode-unit queue, but the Swift
/// side drained it into an unbounded sink: every display-link tick
/// submitted every pending frame to the AVSampleBufferDisplayLayer
/// however far behind it was. A host burst or a slow decode therefore
/// turned into ever-growing latency (and memory) instead of a bounded
/// drop. These limits keep only a few frames queued and drop the
/// excess where dropping is safe: non-IDR frames drop to the next IDR
/// (completing through needIDR() asks the host for one, once per
/// episode). Audio has its own backpressure in the session
/// (pending-duration and in-flight caps) and is not repeated here.
public enum StreamingQueuePolicy {
    /// Pending decode units above this are overflow: drop non-IDR
    /// frames until the queue drains or an IDR arrives.
    public static let videoMaxPending = 6
    public static let videoTargetPending = 2
    /// Frames submitted to the display layer per display-link tick, so
    /// a backlog drains over a few ticks instead of in one
    /// main-thread burst.
    public static let videoMaxSubmitPerTick = 4

    /// Whether a pending video frame should be dropped for overflow.
    /// IDR frames are never dropped: they are the resync point the
    /// following P-frames decode against.
    public static func shouldDropVideoFrame(pending: Int32, isIDR: Bool) -> Bool {
        !isIDR && pending > Int32(videoMaxPending)
    }

    /// Whether to leave frames in the C queue this tick because the
    /// display layer already has enough queued. Only once frames have
    /// flowed and the backlog is small: before the first frame, or
    /// with a real backlog, submitting (or dropping) must not wait on
    /// the layer, or a layer that never reports ready stalls the
    /// stream.
    public static func shouldWaitForDisplayLayer(pending: Int32,
                                                 layerReady: Bool,
                                                 submittedFrames: Int) -> Bool {
        !layerReady && submittedFrames > 0
            && pending <= Int32(videoTargetPending)
    }
}
