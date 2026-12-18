import GenioCore
import SwiftUI
import UIKit

/// Settings: only what changes how Genio works for you. The technical
/// choices (realtime model, coach model and pace, video rate) use sensible
/// defaults; the session's numbers are in the Log.
struct SettingsView: View {
  @ObservedObject var genio: GenioController
  @ObservedObject var glasses: GlassesManager
  @ObservedObject var live: LiveConversationEngine
  @Environment(\.dismiss) private var dismiss
  @AppStorage(LiveProvider.selectionKey) private var provider = LiveProvider.defaultProvider
  @AppStorage(LiveProvider.coachOptInKey) private var useGeminiCoach = false
  @AppStorage(SettingKey.pressType) private var pressType = "shortPress"
  @AppStorage(SettingKey.geminiVoice) private var geminiVoice = LiveConversationEngine.defaultVoice
  @AppStorage(VoiceLanguage.settingKey) private var voiceLanguage = VoiceLanguage.automatic
  @State private var server = LiveProvider.openAIEndpoint
  @State private var hasGeminiKey = LiveProvider.gemini.isConfigured

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Picker("Live provider", selection: $provider) {
            Text(verbatim: LiveProvider.openAI.displayName).tag(LiveProvider.openAI)
            Text(verbatim: LiveProvider.gemini.displayName).tag(LiveProvider.gemini)
          }
          .pickerStyle(.segmented)
          if provider == .gemini {
            Picker("Voice", selection: $geminiVoice) {
              ForEach(LiveConversationEngine.voices, id: \.self) { Text(verbatim: $0).tag($0) }
            }
          }
          Picker("Voice language", selection: $voiceLanguage) {
            Text("Automatic (iPhone)").tag(VoiceLanguage.automatic)
            ForEach(VoiceLanguage.allCases) { Text(verbatim: $0.displayName).tag($0.rawValue) }
          }
        } header: {
          Text("Live provider")
        } footer: {
          if genio.active { Text("End the call to change settings.") }
        }
        .disabled(genio.active)

        if provider == .openAI {
          Section {
            NavigationLink {
              CredentialView(genio: genio, provider: .openAI, server: $server, hasGeminiKey: $hasGeminiKey)
            } label: {
              LabeledContent("Session server") {
                if let host = server?.host {
                  Text(verbatim: host)
                } else {
                  Text("Set up").foregroundStyle(Color.genioViolet)
                }
              }
            }
          } header: {
            Text(verbatim: provider.displayName)
          } footer: {
            Text("The server starts the session. Audio, task details and relevant saved memories go directly to OpenAI. When the camera is on, OpenAI also receives images from your glasses.")
          }
          .disabled(genio.active)

          Section {
            Toggle("Use Gemini for visual checks", isOn: $useGeminiCoach)
            if useGeminiCoach {
              geminiKeyLink
              if !hasGeminiKey {
                Text("Visual checks need a Gemini key. GPT-Live works without one.")
                  .font(.footnote)
                  .foregroundStyle(Color.orange)
              }
            }
          } footer: {
            Text("When enabled, Genio also sends camera images and task details to Google Gemini to check progress and take a closer look. It uses your saved Gemini key.")
          }
          .disabled(genio.active)
        } else {
          Section {
            geminiKeyLink
          } header: {
            Text(verbatim: "Gemini")
          } footer: {
            Text("Your Gemini API key from aistudio.google.com, kept in this iPhone's keychain. Changes apply the next time GENIO starts.")
          }
          .disabled(genio.active)
        }

        Section {
          VStack(alignment: .leading, spacing: 10) {
            Text("Button to start GENIO")
            Picker("Button to start GENIO", selection: $pressType) {
              Text("Short").tag("shortPress")
              Text("Double").tag("doublePress")
              Text("Long").tag("hold")
            }
            .pickerStyle(.segmented)
            .labelsHidden()
          }
          .padding(.vertical, 4)
          NavigationLink {
            HardwareTestView(genio: genio, glasses: glasses, audio: genio.audio)
          } label: {
            Text("Test audio and camera")
          }
        } header: {
          Text("Glasses")
        } footer: {
          Text("The button only starts GENIO; to switch off, say \"Genio stop\". If a short press also takes a photo, pick double or long.")
        }
        .disabled(genio.active)

        Section {
          NavigationLink {
            LogView(genio: genio, live: live)
          } label: {
            LabeledContent("Log") {
              Text("\(genio.log.count) lines")
            }
          }
        } footer: {
          Link(destination: URL(string: "https://github.com/DavideWasTaken/Genio")!) {
            Text(verbatim: "Genio \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "") · GitHub")
          }
          .font(.footnote)
        }
      }
      .navigationTitle("Settings")
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
    }
    .tint(Color.genioViolet)
  }

  private var geminiKeyLink: some View {
    NavigationLink {
      CredentialView(genio: genio, provider: .gemini, server: $server, hasGeminiKey: $hasGeminiKey)
    } label: {
      LabeledContent("Gemini API key") {
        if hasGeminiKey {
          Text("Key saved").foregroundStyle(Color.green)
        } else {
          Text("Key missing").foregroundStyle(Color.orange)
        }
      }
    }
  }
}

/// Changes take effect only on Save. Never prefill a secret or reuse a
/// token entered for a different endpoint.
private struct CredentialView: View {
  @ObservedObject var genio: GenioController
  let provider: LiveProvider
  @Binding var server: URL?
  @Binding var hasGeminiKey: Bool
  @Environment(\.dismiss) private var dismiss
  @State private var editedURL: String?
  @State private var secret = ""
  @State private var showError = false
  @State private var confirmRemoval = false

  private var endpoint: String { editedURL ?? server?.absoluteString ?? "" }
  private var value: String { secret.trimmingCharacters(in: .whitespacesAndNewlines) }
  private var isBroker: Bool { provider == .openAI }
  private var hasSavedValue: Bool { isBroker ? server != nil : hasGeminiKey }
  private var valid: Bool {
    if isBroker {
      return LiveProvider.validatedEndpoint(endpoint) != nil && LiveProvider.validToken(value)
    }
    return !value.isEmpty && !value.lowercased().hasPrefix("sk-")
  }

  var body: some View {
    Form {
      if isBroker {
        Section {
          TextField("Server URL", text: Binding(get: { endpoint }, set: { newURL in
            if newURL != endpoint { secret = "" }
            editedURL = newURL
          }), prompt: Text(verbatim: "https://example.com/api/session"))
          .keyboardType(.URL)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
        } header: {
          Text("Server URL")
        } footer: {
          Text("Use the full HTTPS address ending in /api/session. If you change it, enter the token again.")
            .foregroundStyle(!endpoint.isEmpty && LiveProvider.validatedEndpoint(endpoint) == nil ? Color.orange : Color.secondary)
        }
      }

      Section {
        SecureField(text: $secret) {
          if isBroker { Text("Private app token") } else { Text("Gemini API key") }
        }
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
      } footer: {
        if isBroker {
          Text("Enter the private token from your server (at least 32 characters). Never enter an OpenAI API key. Genio saves the token in this iPhone’s keychain.")
            .foregroundStyle(!value.isEmpty && !LiveProvider.validToken(value) ? Color.orange : Color.secondary)
        } else {
          Text("Enter a Gemini API key from aistudio.google.com.")
        }
      }

      if hasSavedValue {
        Button("Remove saved credentials", role: .destructive) { confirmRemoval = true }
          .confirmationDialog("Remove saved credentials?", isPresented: $confirmRemoval, titleVisibility: .visible) {
            Button("Remove", role: .destructive) { save(removing: true) }
          }
      }
      if genio.active { Text("End the call to change settings.") }
    }
    .disabled(genio.active)
    .navigationTitle(Text(verbatim: provider.displayName))
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .confirmationAction) {
        Button("Save") { save(removing: false) }
          .disabled(genio.active || !valid)
      }
    }
    .alert("Could not update the keychain. Try again.", isPresented: $showError) {
      Button("OK", role: .cancel) {}
    }
  }

  private func save(removing: Bool) {
    guard !genio.active, removing || valid else { return }
    if isBroker {
      let success = removing ? LiveProvider.removeBroker() : LiveProvider.saveBroker(endpoint: endpoint, token: value)
      guard success else { showError = true; return }
      server = removing ? nil : LiveProvider.validatedEndpoint(endpoint)
    } else {
      guard Keychain.saveGeminiKey(removing ? "" : value) else { showError = true; return }
      hasGeminiKey = !removing
      UserDefaults.standard.removeObject(forKey: SettingKey.coachModelResolved)
    }
    secret = ""
    dismiss()
  }
}

/// Checks the hardware before relying on it: which microphone and speaker
/// iOS actually uses (the glasses' over Bluetooth, or the phone's), the mic
/// level, a chime on the speaker, and a fresh camera frame.
struct HardwareTestView: View {
  @ObservedObject var genio: GenioController
  @ObservedObject var glasses: GlassesManager
  @ObservedObject var audio: AudioManager
  @State private var testingAudio = false
  @State private var frame: (UIImage, TimeInterval)?

  var body: some View {
    Form {
      Section {
        if testingAudio {
          LabeledContent("Microphone") { Text(verbatim: audio.route.input) }
          LabeledContent("Speaker") { Text(verbatim: audio.route.output) }
          ProgressView(value: Double(min(1, audio.inputLevel * 4)))
            .tint(audio.micIsGlasses ? Color.green : Color.orange)
          if !audio.micIsGlasses {
            Text("The microphone is not the glasses: check that they are connected as Bluetooth audio in iOS Settings.")
              .font(.footnote)
              .foregroundStyle(Color.orange)
          }
          Button("Stop the audio test") { stopAudio() }
        } else {
          Button("Start the audio test") { Task { await startAudio() } }
        }
        if let error = audio.lastError {
          Text(verbatim: error)
            .font(.footnote)
            .foregroundStyle(Color.red)
        }
      } header: {
        Text("Audio")
      } footer: {
        Text("Speak and watch the bar move. You should hear a chime on the glasses. This uses the same two-way Bluetooth audio as a live call.")
      }

      Section {
        if case let (image, age)? = frame {
          Image(uiImage: image)
            .resizable()
            .scaledToFit()
            .clipShape(RoundedRectangle(cornerRadius: 8))
          Text("Frame from \(age, specifier: "%.1f") s ago")
            .font(.footnote)
            .foregroundStyle(age < 2 ? Color.secondary : Color.orange)
        } else {
          (glasses.status == .connected ? Text("No frame yet.") : Text("Connect the glasses first."))
            .foregroundStyle(.secondary)
        }
        Button("Take a frame") { frame = glasses.latestImage() }
          .disabled(!glasses.cameraActive)
      } header: {
        Text("Camera")
      } footer: {
        Text("The camera turns on only when Genio needs to see, or while this page is open, to save the glasses' battery.")
      }
    }
    .navigationTitle("Test audio and camera")
    .navigationBarTitleDisplayMode(.inline)
    .onAppear { glasses.setCamera(needed: true, by: "test") }
    .onDisappear {
      stopAudio()
      glasses.setCamera(needed: false, by: "test")
    }
  }

  private func startAudio() async {
    audio.onMicrophonePCM = nil
    testingAudio = await audio.configureLive()
    if let chime = Voice.chimeBuffer(.on) { audio.playChime(chime) }
  }

  private func stopAudio() {
    guard testingAudio else { return }
    testingAudio = false
    genio.restoreIdleAudio()
  }
}

/// What Genio heard, said and ran into, newest first, with the live
/// session's numbers on top. "Copy" puts it all on the clipboard, ready to
/// paste into a bug report.
struct LogView: View {
  @ObservedObject var genio: GenioController
  @ObservedObject var live: LiveConversationEngine

  var body: some View {
    List {
      if genio.active {
        Section {
          LabeledContent("Connection") {
            Text(statusText)
              .foregroundStyle(statusColor)
          }
          LabeledContent("Microphone") {
            Text(verbatim: genio.audio.route.input)
              .foregroundStyle(genio.audio.micIsGlasses ? Color.primary : Color.orange)
          }
          if LiveProvider.current == .gemini {
            LabeledContent("Frames sent") {
              Text("\(live.metrics.framesSent) (dropped \(live.metrics.framesDropped), \(Int(live.metrics.frameLatency * 1000)) ms)")
            }
            LabeledContent("Session") {
              Text("\(Int(live.metrics.connectedSeconds / 60)) min · \(live.metrics.totalTokens) tokens")
            }
          } else {
            LabeledContent("Session") {
              Text("\(Int(live.metrics.connectedSeconds)) s")
            }
          }
        }
      }
      Section {
        if genio.log.isEmpty {
          Text("Nothing yet: connect the glasses or start GENIO.")
            .foregroundStyle(.secondary)
        }
        ForEach(Array(genio.log.reversed().enumerated()), id: \.offset) { _, line in
          Text(verbatim: line)
            .font(.system(.footnote, design: .monospaced))
            .textSelection(.enabled)
        }
      }
    }
    .navigationTitle("Log")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Button("Copy") {
          UIPasteboard.general.string = genio.log.joined(separator: "\n")
        }
        .disabled(genio.log.isEmpty)
      }
    }
  }

  private var statusText: String {
    switch live.status {
    case .off: return String(localized: "Off")
    case .connecting: return String(localized: "Connecting…")
    case .live: return String(localized: "Live")
    case .reconnecting(let attempt): return String(localized: "Reconnecting (\(attempt))…")
    case .failed(let why): return why
    }
  }

  private var statusColor: Color {
    switch live.status {
    case .live: return .green
    case .failed: return .red
    case .connecting, .reconnecting: return .orange
    case .off: return .secondary
    }
  }
}
