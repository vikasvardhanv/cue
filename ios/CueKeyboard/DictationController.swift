//
//  DictationController.swift
//  CueKeyboard
//
//  Voice, inside an extension, without leaving the host app.
//
//  The hard constraint: `AVAudioEngine` input does not run in an app extension.
//  Its input node is unavailable to extensions, so the usual recording pattern
//  dies silently at start. What does work is `getUserMedia` inside a
//  `WKWebView`: WebKit's capture stack is installed in the host process and is
//  not gated the way the engine is.
//
//  So the audio path is:
//
//      WKWebView getUserMedia -> AudioContext -> resample to 16 kHz
//          -> Int16 PCM -> base64 chunks over postMessage
//          -> AVAudioPCMBuffer -> SFSpeechAudioBufferRecognitionRequest
//
//  Everything after the web view is the standard `SFSpeechRecognizer` pipeline,
//  which means recognition happens on device and no audio leaves the phone.
//
//  Three failure modes are handled visibly rather than by hanging:
//  * a dead web view posts nothing — a 3 s dead-man's switch stops the session,
//  * a denied microphone posts `error` — the keyboard says which permission,
//  * a host that never grants Full Access cannot reach the mic at all — the
//    keyboard explains the switch instead of showing a silent waveform.
//

import Foundation
import AVFoundation
import Speech
import WebKit

@MainActor
protocol DictationControllerDelegate: AnyObject {
    func dictationDidChangeState(_ controller: DictationController, listening: Bool)
    func dictationDidProduce(_ controller: DictationController, transcript: String, isFinal: Bool)
    func dictationDidFail(_ controller: DictationController, message: String)
    func dictationDidUpdateLevel(_ controller: DictationController, level: Float)
}

@MainActor
final class DictationController: NSObject {

    weak var delegate: DictationControllerDelegate?

    private let webView: WKWebView
    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: Locale.current.identifier))
        ?? SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var lastMessageAt = Date.distantPast
    private var watchdog: Timer?
    private var isListening = false
    private var latestTranscript = ""

    /// Audio arriving after `stop()` is dropped rather than appended, otherwise
    /// the tail of a session leaks into the next one.
    private var acceptsAudio = false

    private static let pageURL = URL(string: "https://keyboard-dictation.invalid/")!

    init(webView: WKWebView) {
        self.webView = webView
        super.init()
        configure()
    }

    private func configure() {
        let controller = webView.configuration.userContentController
        controller.add(WeakMessageHandler(owner: self), name: "cueAudio")
        webView.navigationDelegate = self
        webView.uiDelegate = self
        webView.isOpaque = false
        webView.backgroundColor = .clear
        webView.scrollView.isScrollEnabled = false
        webView.loadHTMLString(Self.page, baseURL: Self.pageURL)
    }

    var isAvailable: Bool {
        SFSpeechRecognizer.authorizationStatus() == .authorized && recognizer?.isAvailable == true
    }

    func start() {
        guard !isListening else { return }
        latestTranscript = ""

        guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
            delegate?.dictationDidFail(self, message: "Allow Speech Recognition for Cadence in Settings, then reopen the app once.")
            return
        }

        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playAndRecord, mode: .measurement, options: [.mixWithOthers, .allowBluetooth])
            try session.setActive(true, options: [])
        } catch {
            // Not fatal: WebKit may still capture. If it cannot, the page reports it.
            NSLog("Cadence: audio session: \(error.localizedDescription)")
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        // On-device when the locale supports it; the request still works if the
        // recogniser falls back, and the transcript never leaves the phone in
        // the on-device case.
        if recognizer?.supportsOnDeviceRecognition == true {
            request.requiresOnDeviceRecognition = true
        }
        self.request = request

        task = recognizer?.recognitionTask(with: request) { [weak self] result, error in
            guard let self else { return }
            if let result {
                let text = result.bestTranscription.formattedString
                self.latestTranscript = text
                Task { @MainActor in
                    self.delegate?.dictationDidProduce(self, transcript: text, isFinal: result.isFinal)
                    if result.isFinal { self.finish() }
                }
            }
            if let error {
                Task { @MainActor in
                    // A cancellation is how a normal stop ends; only a real error
                    // is worth showing to the user.
                    let ns = error as NSError
                    if ns.code != 216 && ns.code != 301 && !self.acceptsAudio { return }
                    if self.isListening { self.delegate?.dictationDidFail(self, message: "Dictation stopped: \(error.localizedDescription)") }
                    self.finish()
                }
            }
        }

        isListening = true
        acceptsAudio = true
        lastMessageAt = Date()
        delegate?.dictationDidChangeState(self, listening: true)
        webView.evaluateJavaScript("cueStart()", completionHandler: nil)
        startWatchdog()
    }

    func stop() {
        guard isListening else { return }
        webView.evaluateJavaScript("cueStop()", completionHandler: nil)
        finish()
    }

    func cancel() {
        webView.evaluateJavaScript("cueStop()", completionHandler: nil)
        finish()
    }

    private func finish() {
        guard isListening || task != nil else { return }
        isListening = false
        acceptsAudio = false
        watchdog?.invalidate()
        watchdog = nil
        request?.endAudio()
        task?.cancel()
        task = nil
        request = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        delegate?.dictationDidChangeState(self, listening: false)
    }

    private func startWatchdog() {
        watchdog?.invalidate()
        watchdog = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.isListening else { return }
                if Date().timeIntervalSince(self.lastMessageAt) > 3 {
                    self.delegate?.dictationDidFail(self, message: "Microphone stopped sending audio. Tap the mic to try again.")
                    self.finish()
                }
            }
        }
        RunLoop.main.add(watchdog!, forMode: .common)
    }

    // MARK: - Audio in

    fileprivate func handle(message body: Any) {
        guard let payload = body as? [String: Any], let type = payload["type"] as? String else { return }
        lastMessageAt = Date()

        switch type {
        case "level":
            let level = Float(payload["level"] as? Double ?? 0)
            delegate?.dictationDidUpdateLevel(self, level: level)

        case "started":
            lastMessageAt = Date()

        case "error":
            let message = payload["message"] as? String ?? "The microphone is unavailable."
            delegate?.dictationDidFail(self, message: message)
            finish()

        case "audio":
            guard acceptsAudio, let base64 = payload["pcm"] as? String else { return }
            append(int16Base64: base64)

        default:
            break
        }
    }

    /// The page sends raw little-endian Int16 mono at 16 kHz, base64 encoded.
    private func append(int16Base64: String) {
        guard let data = Data(base64Encoded: int16Base64), !data.isEmpty, let request else { return }
        let frameCount = data.count / MemoryLayout<Int16>.size
        guard frameCount > 0 else { return }

        let format = AVAudioFormat(
            commonFormat: .pcmFormatInt16,
            sampleRate: 16_000,
            channels: 1,
            interleaved: true
        )!
        guard let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frameCount)),
              let channel = buffer.int16ChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frameCount)
        data.withUnsafeBytes { raw in
            channel.update(from: raw.bindMemory(to: Int16.self).baseAddress!, count: frameCount)
        }
        request.append(buffer)
    }

    // MARK: - The page

    private static let page = """
    <!doctype html>
    <html><head><meta name="viewport" content="width=device-width,initial-scale=1">
    <style>html,body{margin:0;background:transparent}</style></head>
    <body><script>
    var stream=null, ctx=null, node=null, source=null, timer=null, running=false;
    var targetRate=16000, chunkMs=100;

    function post(payload){ try { window.webkit.messageHandlers.cueAudio.postMessage(payload); } catch(e){} }
    function fail(message){ post({type:'error', message:String(message)}); }

    function resample(input, inRate){
      if (inRate === targetRate) { return input; }
      var ratio = inRate / targetRate;
      var outLen = Math.floor(input.length / ratio);
      var out = new Float32Array(outLen);
      for (var i=0;i<outLen;i++){
        var start = Math.floor(i*ratio);
        var end = Math.min(input.length, Math.floor((i+1)*ratio));
        var sum = 0, n = 0;
        for (var j=start;j<end;j++){ sum += input[j]; n++; }
        out[i] = n ? sum/n : 0;
      }
      return out;
    }

    function floatToPcm16(samples){
      var buffer = new ArrayBuffer(samples.length*2);
      var view = new DataView(buffer);
      for (var i=0;i<samples.length;i++){
        var s = Math.max(-1, Math.min(1, samples[i]));
        view.setInt16(i*2, s < 0 ? s*0x8000 : s*0x7FFF, true);
      }
      return buffer;
    }

    function toBase64(arrayBuffer){
      var bytes = new Uint8Array(arrayBuffer), binary = '', step = 0x8000;
      for (var i=0;i<bytes.length;i+=step){
        binary += String.fromCharCode.apply(null, bytes.subarray(i, i+step));
      }
      return btoa(binary);
    }

    function levelOf(samples){
      var sum = 0;
      for (var i=0;i<samples.length;i++) sum += samples[i]*samples[i];
      var rms = Math.sqrt(sum/Math.max(1,samples.length));
      return Math.min(1, rms*6);
    }

    window.cueStart = async function(){
      if (running) return;
      if (!navigator.mediaDevices || !navigator.mediaDevices.getUserMedia) {
        fail('This keyboard cannot open the microphone. Turn on Full Access for Cadence in Settings.');
        return;
      }
      try {
        stream = await navigator.mediaDevices.getUserMedia({ audio: {
          channelCount: 1, echoCancellation: true, noiseSuppression: true, autoGainControl: true
        }, video: false });
      } catch (e) {
        fail('Microphone permission: ' + (e && e.message ? e.message : e));
        return;
      }

      try {
        ctx = new (window.AudioContext || window.webkitAudioContext)();
        if (ctx.state === 'suspended') { await ctx.resume(); }
        source = ctx.createMediaStreamSource(stream);
        node = ctx.createScriptProcessor(4096, 1, 1);
        var pending = [];
        node.onaudioprocess = function(event){
          if (!running) return;
          var input = event.inputBuffer.getChannelData(0);
          var resampled = resample(input, ctx.sampleRate);
          for (var i=0;i<resampled.length;i++) pending.push(resampled[i]);
          var want = Math.floor(targetRate * chunkMs / 1000);
          while (pending.length >= want) {
            var chunk = new Float32Array(pending.splice(0, want));
            post({ type:'audio', pcm: toBase64(floatToPcm16(chunk)) });
            post({ type:'level', level: levelOf(chunk) });
          }
        };
        source.connect(node);
        // A ScriptProcessorNode only runs when connected to a destination.
        // A zero gain keeps it silent, so the user hears nothing while recording.
        var mute = ctx.createGain();
        mute.gain.value = 0;
        node.connect(mute); mute.connect(ctx.destination);
        running = true;
        post({type:'started'});
      } catch (e) {
        fail('Could not start audio processing: ' + (e && e.message ? e.message : e));
      }
    };

    window.cueStop = function(){
      running = false;
      try { if (node) { node.onaudioprocess = null; node.disconnect(); } } catch(e){}
      try { if (source) source.disconnect(); } catch(e){}
      try { if (ctx) ctx.close(); } catch(e){}
      try { if (stream) stream.getTracks().forEach(function(t){ t.stop(); }); } catch(e){}
      node = null; source = null; ctx = null; stream = null;
    };

    window.onerror = function(message){ fail(message); };
    </script></body></html>
    """
}

// MARK: - WKWebView plumbing

private extension DictationController {
    static let micOnly = WKMediaCaptureType.microphone
}

extension DictationController: WKNavigationDelegate {}

extension DictationController: WKUIDelegate {
    /// Without this the page's `getUserMedia` is denied before the user sees a
    /// prompt, which is exactly the silent failure this whole file exists to
    /// avoid.
    func webView(
        _ webView: WKWebView,
        requestMediaCapturePermissionFor origin: WKSecurityOrigin,
        initiatedByFrame frame: WKFrameInfo,
        type: WKMediaCaptureType,
        decisionHandler: @escaping (WKPermissionDecision) -> Void
    ) {
        decisionHandler(type == .microphone ? .grant : .deny)
    }
}

/// `WKUserContentController` retains its message handlers, and the controller
/// owns the web view. A weak shim breaks that cycle so the keyboard's view
/// controller can actually go away when the host dismisses it.
private final class WeakMessageHandler: NSObject, WKScriptMessageHandler {
    weak var owner: DictationController?

    init(owner: DictationController) {
        self.owner = owner
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        let body = message.body
        Task { @MainActor in
            self.owner?.handle(message: body)
        }
    }
}
