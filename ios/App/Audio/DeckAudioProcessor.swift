import AVFoundation
import Foundation
import MediaToolbox
import os
import SoundsibleContract
import SoundsibleCore

/// Bridges one `AVPlayer` deck's decoded PCM buffers through `DjDeckEffects`,
/// ReplayGain 2.0 linear gain (`LoudnessPolicy`), and `DjMixLimiter`.
///
/// Marked `nonisolated` so `MTAudioProcessingTap` CoreAudio render callbacks run
/// safely on CoreAudio's real-time threads with zero MainActor isolation assertions
/// and zero heap allocations in `process`.
nonisolated final class DeckAudioProcessor: @unchecked Sendable {
    struct Parameters: Sendable {
        var loudnessLinearGain: Double = 1.0
        var dryGain: Double = 1.0
        var lowDb: Double = DjMixCurve.neutralLowDb
        var filterHz: Double = DjMixCurve.neutralFilterHz
        var echoDelaySeconds: Double = 0.0
        var echoWet: Double = 0.0
        var mixActive: Bool = false

        var requiresProcessing: Bool {
            abs(loudnessLinearGain - 1.0) > 1e-4
                || abs(dryGain - 1.0) > 1e-4
                || abs(lowDb) > 0.01
                || filterHz < 21_999
                || (echoDelaySeconds > 0 && echoWet > 1e-5)
                || mixActive
        }
    }

    private final class TapContext: @unchecked Sendable {
        let paramLock = OSAllocatedUnfairLock(initialState: Parameters())
        var effects = DjDeckEffects()
        var limiter = DjMixLimiter()
        var sampleRate: Double = 44_100
        var channels: Int = 2
        var isFloatPCM: Bool = false
        var isNonInterleaved: Bool = false
        var interleavedScratch: [Float] = []
        var maxFrames: Int = 0
    }

    private let context = TapContext()

    func setLoudnessLinearGain(_ gain: Double) {
        let clamped = gain.isFinite ? min(LoudnessPolicy.maxLinear, max(LoudnessPolicy.minLinear, gain)) : 1.0
        context.paramLock.withLock { $0.loudnessLinearGain = clamped }
    }

    func updateMixParameters(
        dryGain: Double,
        lowDb: Double,
        filterHz: Double,
        echoDelaySeconds: Double,
        echoWet: Double,
        mixActive: Bool
    ) {
        context.paramLock.withLock {
            $0.dryGain = dryGain
            $0.lowDb = lowDb
            $0.filterHz = filterHz
            $0.echoDelaySeconds = echoDelaySeconds
            $0.echoWet = echoWet
            $0.mixActive = mixActive
        }
    }

    func resetMixEffects() {
        context.paramLock.withLock {
            $0.dryGain = 1.0
            $0.lowDb = DjMixCurve.neutralLowDb
            $0.filterHz = DjMixCurve.neutralFilterHz
            $0.echoDelaySeconds = 0.0
            $0.echoWet = 0.0
            $0.mixActive = false
        }
    }

    @MainActor
    func makeAudioMix(for track: AVAssetTrack) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passUnretained(context).toOpaque(),
            init: { _, clientInfo, tapStorageOut in
                guard let clientInfo else { return }
                let ctx = Unmanaged<TapContext>.fromOpaque(clientInfo).takeUnretainedValue()
                tapStorageOut.pointee = Unmanaged.passRetained(ctx).toOpaque()
            },
            finalize: { tap in
                let storage = MTAudioProcessingTapGetStorage(tap)
                Unmanaged<TapContext>.fromOpaque(storage).release()
            },
            prepare: { tap, maxFrames, processingFormat in
                let ctx = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                let asbd = processingFormat.pointee
                let isPCM = asbd.mFormatID == kAudioFormatLinearPCM
                let isFloat = (asbd.mFormatFlags & kAudioFormatFlagIsFloat) != 0 && asbd.mBitsPerChannel == 32
                ctx.isFloatPCM = isPCM && isFloat
                ctx.isNonInterleaved = (asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved) != 0
                ctx.sampleRate = Double(max(8_000, asbd.mSampleRate))
                ctx.channels = Int(min(2, max(1, asbd.mChannelsPerFrame)))
                ctx.maxFrames = Int(max(0, maxFrames))
                let needed = ctx.maxFrames * 2
                if ctx.interleavedScratch.count < needed {
                    ctx.interleavedScratch = [Float](repeating: 0, count: needed)
                }
                ctx.effects.configure(sampleRate: ctx.sampleRate, channels: ctx.channels)
                ctx.limiter.configure(sampleRate: ctx.sampleRate)
            },
            unprepare: { tap in
                let ctx = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                ctx.effects.reset()
                ctx.limiter.reset()
            },
            process: { tap, numberFrames, _, bufferListInOut, numberFramesOut, flagsOut in
                let ctx = Unmanaged<TapContext>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                var sourceFlags: MTAudioProcessingTapFlags = 0
                var framesRead: CMItemCount = 0
                let status = MTAudioProcessingTapGetSourceAudio(
                    tap, numberFrames, bufferListInOut, &sourceFlags, nil, &framesRead
                )
                flagsOut.pointee = sourceFlags
                numberFramesOut.pointee = framesRead
                guard status == noErr, framesRead > 0, ctx.isFloatPCM else { return }

                let params = ctx.paramLock.withLock { $0 }
                guard params.requiresProcessing else { return }

                let frames = min(Int(framesRead), ctx.maxFrames)
                let ch = ctx.channels
                guard frames > 0, ch > 0 else { return }

                let abl = UnsafeMutableAudioBufferListPointer(bufferListInOut)
                guard !abl.isEmpty else { return }

                ctx.effects.dryGain = params.dryGain
                ctx.effects.level = params.loudnessLinearGain
                ctx.effects.setLowShelf(db: params.lowDb)
                ctx.effects.setLowpass(frequencyHz: params.filterHz)
                ctx.effects.setEchoDelay(seconds: params.echoDelaySeconds)
                ctx.effects.echoWet = params.echoWet
                ctx.limiter.setMixActive(params.mixActive)

                if !ctx.isNonInterleaved, abl.count >= 1,
                   let data = abl[0].mData?.assumingMemoryBound(to: Float.self),
                   Int(abl[0].mDataByteSize) >= frames * ch * MemoryLayout<Float>.size {
                    ctx.effects.process(interleaved: data, frameCount: frames, channels: ch)
                    ctx.limiter.process(interleaved: data, frameCount: frames, channels: ch)
                    return
                }

                guard ctx.interleavedScratch.count >= frames * ch else { return }
                let bufferCount = min(ch, abl.count)
                guard bufferCount > 0 else { return }

                ctx.interleavedScratch.withUnsafeMutableBufferPointer { scratch in
                    guard let basePtr = scratch.baseAddress else { return }
                    for c in 0..<bufferCount {
                        guard let src = abl[c].mData?.assumingMemoryBound(to: Float.self),
                              Int(abl[c].mDataByteSize) >= frames * MemoryLayout<Float>.size else { return }
                        for f in 0..<frames {
                            basePtr[f * bufferCount + c] = src[f]
                        }
                    }

                    ctx.effects.process(interleaved: basePtr, frameCount: frames, channels: bufferCount)
                    ctx.limiter.process(interleaved: basePtr, frameCount: frames, channels: bufferCount)

                    for c in 0..<bufferCount {
                        guard let dst = abl[c].mData?.assumingMemoryBound(to: Float.self),
                              Int(abl[c].mDataByteSize) >= frames * MemoryLayout<Float>.size else { continue }
                        for f in 0..<frames {
                            dst[f] = basePtr[f * bufferCount + c]
                        }
                    }
                }
            }
        )

        var tapRef: Unmanaged<MTAudioProcessingTap>?
        let status = MTAudioProcessingTapCreate(
            kCFAllocatorDefault,
            &callbacks,
            kMTAudioProcessingTapCreationFlag_PostEffects,
            &tapRef
        )
        guard status == noErr, let tap = tapRef?.takeRetainedValue() else {
            Log.audio.warning("Could not create MTAudioProcessingTap (status \(status, privacy: .public))")
            return nil
        }

        let inputParams = AVMutableAudioMixInputParameters(track: track)
        inputParams.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [inputParams]
        return mix
    }
}
