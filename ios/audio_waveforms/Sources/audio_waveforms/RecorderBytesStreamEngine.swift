//
//  RecorderBytesStreamHandler.swift
//  audio_waveforms
//
//  Created by Ujas Majithiya on 10/04/25.
//

import Flutter
import Foundation
import AVFAudio
import Accelerate

class RecorderBytesStreamEngine {
    private var audioEngine = AVAudioEngine()
    private var flutterChannel: FlutterMethodChannel
    // Written on the main thread and read on the audio render thread.
    private let pausedLock = NSLock()
    private var _paused: Bool = false
    private var paused: Bool {
        get { pausedLock.lock(); defer { pausedLock.unlock() }; return _paused }
        set { pausedLock.lock(); _paused = newValue; pausedLock.unlock() }
    }
    /// Length of the recording in milliseconds, read on the main thread. Taken from the recorder,
    /// since this engine drifts from it when the app is suspended and stops during a call.
    var recordedDuration: () -> Int = { 0 }
    private var configurationObserver: NSObjectProtocol?

    init(channel: FlutterMethodChannel) {
        flutterChannel = channel
    }

    /// Starts the audio engine with a fresh input tap. Throws if the engine fails to start; the
    /// caller owns replying to Flutter so the result is sent exactly once.
    func attach() throws {
        // A recording stopped while paused must not leave the next one paused.
        paused = false
        // The engine stops by itself when the microphone changes, for example to a headset.
        if configurationObserver == nil {
            configurationObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange, object: audioEngine, queue: .main
            ) { [weak self] _ in
                guard let self, !self.paused, !self.audioEngine.isRunning else { return }
                try? self.startEngine()
            }
        }
        try startEngine()
    }

    private func startEngine() throws {
        let inputNode = audioEngine.inputNode

        // Reset any previous engine/tap state before installing a new tap.
        // Installing a tap on a bus that already has one throws a fatal
        // `nullptr == Tap()` exception (see issue #487). This also cleans up
        // a tap leaked when a prior `audioEngine.start()` failed.
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        inputNode.removeTap(onBus: 0)

        // Without a microphone, for example during a call, `installTap` would crash.
        guard inputNode.outputFormat(forBus: 0).sampleRate > 0 else {
            throw NSError(domain: Constants.audioWaveforms, code: 0, userInfo: [
                NSLocalizedDescriptionKey: "No microphone available",
            ])
        }

        inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { (buffer, time) in
            if self.paused {
                return
            }
            if let (convertedBytes, normalizedRms) = self.convertToFlutterType(buffer) {
                self.sendToFlutter(convertedBytes, normalizedRms: normalizedRms)
            }
        }
        do {
            try audioEngine.start()
        } catch {
            // Remove the tap so a failed start doesn't leak it onto the bus,
            // which would crash the next `attach` with `nullptr == Tap()`.
            inputNode.removeTap(onBus: 0)
            throw error
        }
    }

    func pause() {
        paused = true
    }

    func resume() throws {
        paused = false
        // A call or another app's audio stops the engine for good.
        if !audioEngine.isRunning {
            try startEngine()
        }
    }

    func detach() {
        paused = false
        if let configurationObserver {
            NotificationCenter.default.removeObserver(configurationObserver)
        }
        configurationObserver = nil
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
    }

    private func convertToFlutterType(_ buffer: AVAudioPCMBuffer) -> (FlutterStandardTypedData, Double)? {
        guard let channelData = buffer.floatChannelData?[0] else { return nil }
        let frameLength = Int(buffer.frameLength)

        // Convert Float32 buffer to UInt8 (byte array)
        var audioSamples = [Float32](repeating: 0.0, count: frameLength)
        var sumOfSquares: Float = 0.0

        for i in 0..<frameLength {
            audioSamples[i] = channelData[i]
            sumOfSquares += channelData[i] * channelData[i]
        }

        // Calculate RMS
        var rms: Float = 0.0
        vDSP_rmsqv(
            audioSamples, 1, &rms,
            vDSP_Length(frameLength)
        )

        // Normalize RMS to 0-1 range (assuming max amplitude is 1.0 for Float32)
        let normalizedRms = Double(min(rms, 1.0))

        let byteBuffer = audioSamples.withUnsafeBufferPointer { bufferPointer in
            return Data(buffer: bufferPointer)
        }
        let convertedBuffer = FlutterStandardTypedData(bytes: byteBuffer)
        return (convertedBuffer, normalizedRms)

    }

    private func sendToFlutter(_ buffer: FlutterStandardTypedData, normalizedRms: Double) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            flutterChannel.invokeMethod(Constants.onAudioChunk, arguments: [
                Constants.bytes: buffer,
                Constants.normalisedRms: normalizedRms,
                Constants.recordedDuration: recordedDuration(),
            ])
        }
    }
}
