import AVFoundation
import CoreMedia
import Foundation

/// ReplayKit App 音訊 PCM -> AAC-LC 編碼器。
///
/// 輸出固定為 48 kHz、立體聲、約 128 kbps，封包是 raw AAC frame
/// （不含 ADTS header）；Android 端以 AudioSpecificConfig 設定 MediaCodec。
/// 只處理 .audioApp，不處理麥克風 .audioMic。
final class AACEncoder {
    struct EncodedAudio {
        let data: Data
        let timestampUs: UInt64
    }

    var onEncodedAudio: ((EncodedAudio) -> Void)?
    var onConfigurationReady: (() -> Void)?

    private var converter: AVAudioConverter?
    private var inputFormat: AVAudioFormat?
    private var hasAnnouncedConfiguration = false
    private var nextOutputTimestampUs: UInt64?
    private let packetDurationUs: UInt64 = 1_024 * 1_000_000 / 48_000

    func encode(sampleBuffer: CMSampleBuffer) {
        guard let pcmBuffer = makePCMBuffer(from: sampleBuffer) else { return }
        guard let converter = prepareConverter(for: pcmBuffer.format) else { return }

        if !hasAnnouncedConfiguration {
            hasAnnouncedConfiguration = true
            onConfigurationReady?()
        }

        let pts = CMSampleBufferGetPresentationTimeStamp(sampleBuffer)
        let inputTimestampUs = UInt64(max(0, CMTimeGetSeconds(pts)) * 1_000_000)
        if let next = nextOutputTimestampUs,
           inputTimestampUs > next + 200_000 || next > inputTimestampUs + 200_000 {
            // 長時間無聲音或時間軸跳動時，重新對齊到目前輸入時間。
            nextOutputTimestampUs = inputTimestampUs
        } else if nextOutputTimestampUs == nil {
            nextOutputTimestampUs = inputTimestampUs
        }

        var suppliedInput = false
        while true {
            let outputBuffer = AVAudioCompressedBuffer(
                format: converter.outputFormat,
                packetCapacity: 8,
                maximumPacketSize: max(1, converter.maximumOutputPacketSize)
            )
            var conversionError: NSError?
            let status = converter.convert(to: outputBuffer, error: &conversionError) { _, outStatus in
                if suppliedInput {
                    outStatus.pointee = .noDataNow
                    return nil
                }
                suppliedInput = true
                outStatus.pointee = .haveData
                return pcmBuffer
            }

            emitPackets(from: outputBuffer)

            switch status {
            case .haveData:
                // 可能還有已編碼封包，繼續取；但輸入已供應完，
                // 下一輪若沒有輸出就結束，避免忙碌迴圈。
                if outputBuffer.packetCount == 0 { return }
                continue
            case .inputRanDry, .endOfStream, .error:
                return
            @unknown default:
                return
            }
        }
    }

    func invalidate() {
        converter = nil
        inputFormat = nil
        hasAnnouncedConfiguration = false
        nextOutputTimestampUs = nil
    }

    private func prepareConverter(for format: AVAudioFormat) -> AVAudioConverter? {
        if let converter, let inputFormat,
           inputFormat.sampleRate == format.sampleRate,
           inputFormat.channelCount == format.channelCount,
           inputFormat.commonFormat == format.commonFormat,
           inputFormat.isInterleaved == format.isInterleaved {
            return converter
        }

        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: CastProtocol.audioSampleRate,
            AVNumberOfChannelsKey: CastProtocol.audioChannelCount,
            AVEncoderBitRateKey: CastProtocol.audioBitRate
        ]
        guard let outputFormat = AVAudioFormat(settings: outputSettings),
              let newConverter = AVAudioConverter(from: format, to: outputFormat) else {
            return nil
        }
        newConverter.bitRate = CastProtocol.audioBitRate
        converter = newConverter
        inputFormat = format
        hasAnnouncedConfiguration = false
        nextOutputTimestampUs = nil
        return newConverter
    }

    private func makePCMBuffer(from sampleBuffer: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let formatDescription = CMSampleBufferGetFormatDescription(sampleBuffer),
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(formatDescription),
              streamDescription.pointee.mFormatID == kAudioFormatLinearPCM else {
            return nil
        }

        var asbd = streamDescription.pointee
        guard let format = AVAudioFormat(streamDescription: &asbd) else { return nil }
        let frameCount = CMSampleBufferGetNumSamples(sampleBuffer)
        guard frameCount > 0,
              let pcmBuffer = AVAudioPCMBuffer(
                pcmFormat: format,
                frameCapacity: AVAudioFrameCount(frameCount)
              ) else {
            return nil
        }
        pcmBuffer.frameLength = AVAudioFrameCount(frameCount)

        let channelCount = max(1, Int(asbd.mChannelsPerFrame))
        let bufferListSize = MemoryLayout<AudioBufferList>.size
            + (channelCount - 1) * MemoryLayout<AudioBuffer>.size
        let temporaryList = UnsafeMutableRawPointer.allocate(
            byteCount: bufferListSize,
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { temporaryList.deallocate() }
        let temporaryBufferList = temporaryList.assumingMemoryBound(to: AudioBufferList.self)
        var retainedBlockBuffer: CMBlockBuffer?
        let status = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            sampleBuffer,
            bufferListSizeNeededOut: nil,
            audioBufferListOut: temporaryBufferList,
            audioBufferListSize: bufferListSize,
            blockBufferAllocator: kCFAllocatorDefault,
            blockBufferMemoryAllocator: kCFAllocatorDefault,
            flags: kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment,
            blockBufferOut: &retainedBlockBuffer
        )
        guard status == noErr else { return nil }

        // 把資料複製進 AVAudioPCMBuffer 自己配置的記憶體。
        // 不能直接沿用 CMSampleBuffer 的指標，否則 retainedBlockBuffer
        // 釋放後指標會失效。
        let sourceBuffers = UnsafeMutableAudioBufferListPointer(temporaryBufferList)
        let destinationBuffers = UnsafeMutableAudioBufferListPointer(pcmBuffer.mutableAudioBufferList)
        guard sourceBuffers.count == destinationBuffers.count else { return nil }
        for index in 0..<sourceBuffers.count {
            let source = sourceBuffers[index]
            let destination = destinationBuffers[index]
            let byteCount = min(Int(source.mDataByteSize), Int(destination.mDataByteSize))
            guard byteCount > 0,
                  let sourceData = source.mData,
                  let destinationData = destination.mData else {
                continue
            }
            destinationData.copyMemory(from: sourceData, byteCount: byteCount)
            destinationBuffers[index].mDataByteSize = UInt32(byteCount)
        }
        _ = retainedBlockBuffer
        return pcmBuffer
    }

    private func emitPackets(from buffer: AVAudioCompressedBuffer) {
        guard buffer.packetCount > 0,
              let packetDescriptions = buffer.packetDescriptions else {
            return
        }
        let baseAddress = buffer.data
        for index in 0..<Int(buffer.packetCount) {
            let description = packetDescriptions[index]
            let offset = Int(description.mStartOffset)
            let size = Int(description.mDataByteSize)
            guard offset >= 0, size > 0, offset + size <= buffer.byteLength else { continue }
            let data = Data(bytes: baseAddress.advanced(by: offset), count: size)
            let timestamp = nextOutputTimestampUs ?? 0
            nextOutputTimestampUs = timestamp + packetDurationUs
            onEncodedAudio?(EncodedAudio(data: data, timestampUs: timestamp))
        }
    }
}
