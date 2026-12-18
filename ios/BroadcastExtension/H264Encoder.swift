import CoreMedia
import Foundation
import VideoToolbox

/// VideoToolbox H.264 編碼器。
///
/// 輸出為 Annex B access unit（每個 NAL 前加 00 00 00 01），
/// 關鍵幀前會附上 SPS/PPS，方便 Android MediaCodec 直接解碼。
/// 目標為 1080p 等級畫質：長邊最高 1920、60 fps。Broadcast Extension 記憶體上限很低，因此仍需靠背壓丟棄非關鍵幀避免累積。
final class H264Encoder {
    struct EncodedFrame {
        let annexBData: Data
        let isKeyframe: Bool
        let sps: Data?
        let pps: Data?
        let width: Int
        let height: Int
        let timestampUs: UInt64
    }

    var onEncodedFrame: ((EncodedFrame) -> Void)?

    private(set) var width = 0
    private(set) var height = 0
    private var session: VTCompressionSession?
    private var forceNextKeyframe = true
    private let maxLongEdge = 1920
    private let frameRate = 60

    /// 依來源尺寸準備編碼器；尺寸改變（例如旋轉）時重建並強制關鍵幀。
    /// 回傳實際編碼尺寸。
    @discardableResult
    func prepare(sourceWidth: Int, sourceHeight: Int) -> (width: Int, height: Int) {
        let target = Self.scaledSize(
            width: sourceWidth,
            height: sourceHeight,
            maxLongEdge: maxLongEdge
        )
        if session == nil || target.width != width || target.height != height {
            invalidate()
            width = target.width
            height = target.height
            createSession()
            forceNextKeyframe = true
        }
        return target
    }

    func requestKeyframe() {
        forceNextKeyframe = true
    }

    func encode(pixelBuffer: CVPixelBuffer, presentationTime: CMTime) {
        guard let session else { return }

        var frameProperties: CFDictionary?
        if forceNextKeyframe {
            frameProperties = [
                kVTEncodeFrameOptionKey_ForceKeyFrame: true
            ] as CFDictionary
            forceNextKeyframe = false
        }

        let status = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pixelBuffer,
            presentationTimeStamp: presentationTime,
            duration: CMTime(value: 1, timescale: CMTimeScale(frameRate)),
            frameProperties: frameProperties,
            sourceFrameRefcon: nil,
            infoFlagsOut: nil
        )
        if status != noErr {
            forceNextKeyframe = true
        }
    }

    func invalidate() {
        if let session {
            VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
            VTCompressionSessionInvalidate(session)
        }
        session = nil
    }

    deinit {
        invalidate()
    }

    private func createSession() {
        var newSession: VTCompressionSession?
        let callback: VTCompressionOutputCallback = { refcon, _, status, _, sampleBuffer in
            guard status == noErr, let sampleBuffer, let refcon else { return }
            let encoder = Unmanaged<H264Encoder>.fromOpaque(refcon).takeUnretainedValue()
            encoder.handleEncodedSampleBuffer(sampleBuffer)
        }

        let status = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_H264,
            encoderSpecification: nil,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: callback,
            refcon: Unmanaged.passUnretained(self).toOpaque(),
            compressionSessionOut: &newSession
        )
        guard status == noErr, let newSession else {
            session = nil
            return
        }
        session = newSession

        VTSessionSetProperty(session!, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        VTSessionSetProperty(
            session!,
            key: kVTCompressionPropertyKey_ProfileLevel,
            value: kVTProfileLevel_H264_Main_AutoLevel
        )
        VTSessionSetProperty(
            session!,
            key: kVTCompressionPropertyKey_ExpectedFrameRate,
            value: NSNumber(value: frameRate)
        )
        // 每 2 秒一個關鍵幀；丟幀或新連線時會另外強制。
        VTSessionSetProperty(
            session!,
            key: kVTCompressionPropertyKey_MaxKeyFrameInterval,
            value: NSNumber(value: frameRate * 2)
        )
        VTSessionSetProperty(
            session!,
            key: kVTCompressionPropertyKey_AverageBitRate,
            value: NSNumber(value: 12_000_000)
        )
        VTSessionSetProperty(
            session!,
            key: kVTCompressionPropertyKey_DataRateLimits,
            value: [NSNumber(value: 16_000_000 / 8), NSNumber(value: 1)] as CFArray
        )
        VTSessionSetProperty(
            session!,
            key: kVTCompressionPropertyKey_AllowFrameReordering,
            value: kCFBooleanFalse
        )
        VTCompressionSessionPrepareToEncodeFrames(session!)
    }

    private func handleEncodedSampleBuffer(_ sampleBuffer: CMSampleBuffer) {
        guard let dataBuffer = CMSampleBufferGetDataBuffer(sampleBuffer),
              let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer) else {
            return
        }

        let isKeyframe = Self.isKeyframe(sampleBuffer)
        var sps: Data?
        var pps: Data?
        if isKeyframe {
            sps = Self.parameterSet(at: 0, from: formatDescription)
            pps = Self.parameterSet(at: 1, from: formatDescription)
        }

        // VideoToolbox 輸出 AVCC 格式：每個 NAL 前有 4-byte big-endian 長度。
        // 轉成 Annex B：每個 NAL 前改放 00 00 00 01。
        var annexB = Data()
        if isKeyframe, let sps, let pps {
            annexB.appendAnnexBNAL(sps)
            annexB.appendAnnexBNAL(pps)
        }

        var totalLength = 0
        var dataPointer: UnsafeMutablePointer<Int8>?
        let blockStatus = CMBlockBufferGetDataPointer(
            dataBuffer,
            atOffset: 0,
            lengthAtOffsetOut: nil,
            totalLengthOut: &totalLength,
            dataPointerOut: &dataPointer
        )
        guard blockStatus == noErr, let dataPointer, totalLength > 4 else { return }

        let bytes = UnsafeRawBufferPointer(start: dataPointer, count: totalLength)
        var offset = 0
        while offset + 4 <= totalLength {
            let nalLength = Int(bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self).bigEndian)
            offset += 4
            guard nalLength > 0, offset + nalLength <= totalLength else { break }
            let nal = Data(bytes: bytes.baseAddress!.advanced(by: offset), count: nalLength)
            annexB.appendAnnexBNAL(nal)
            offset += nalLength
        }
        guard !annexB.isEmpty else { return }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let timestampUs = UInt64(max(0, CMTimeGetSeconds(pts)) * 1_000_000)

        onEncodedFrame?(
            EncodedFrame(
                annexBData: annexB,
                isKeyframe: isKeyframe,
                sps: sps,
                pps: pps,
                width: width,
                height: height,
                timestampUs: timestampUs
            )
        )
    }

    private static func isKeyframe(_ sampleBuffer: CMSampleBuffer) -> Bool {
        guard let attachments = CMSampleBufferGetSampleAttachmentsArray(
            sampleBuffer,
            createIfNecessary: false
        ) as? [[CFString: Any]], let first = attachments.first else {
            return true
        }
        // NotSync = true 表示不是同步幀（非關鍵幀）。
        if let notSync = first[kCMSampleAttachmentKey_NotSync] as? Bool {
            return !notSync
        }
        return true
    }

    private static func parameterSet(
        at index: Int,
        from formatDescription: CMFormatDescription
    ) -> Data? {
        var parameterSetPointer: UnsafePointer<UInt8>?
        var parameterSetSize = 0
        var parameterSetCount = 0
        var nalUnitHeaderLength: Int32 = 0
        let status = CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
            formatDescription,
            parameterSetIndex: index,
            parameterSetPointerOut: &parameterSetPointer,
            parameterSetSizeOut: &parameterSetSize,
            parameterSetCountOut: &parameterSetCount,
            nalUnitHeaderLengthOut: &nalUnitHeaderLength
        )
        guard status == noErr, let parameterSetPointer, parameterSetSize > 0 else {
            return nil
        }
        return Data(bytes: parameterSetPointer, count: parameterSetSize)
    }

    private static func scaledSize(
        width: Int,
        height: Int,
        maxLongEdge: Int
    ) -> (width: Int, height: Int) {
        guard width > 0, height > 0 else { return (1920, 1080) }
        let longEdge = max(width, height)
        let scale = longEdge > maxLongEdge ? Double(maxLongEdge) / Double(longEdge) : 1.0
        // H.264 需要偶數尺寸。
        let scaledWidth = max(2, Int((Double(width) * scale).rounded()) & ~1)
        let scaledHeight = max(2, Int((Double(height) * scale).rounded()) & ~1)
        return (scaledWidth, scaledHeight)
    }
}

private extension Data {
    mutating func appendAnnexBNAL(_ nal: Data) {
        append(contentsOf: [0x00, 0x00, 0x00, 0x01])
        append(nal)
    }
}
