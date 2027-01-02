<p align="center">
  <img src="assets/app_icon_ios_1024.png" alt="Ollama App Logo" width="150"/>
</p>

<h1 align="center">Ollama App iOS</h1>

<p align="center">
  <a href="README.md"><strong>English</strong></a> /
  <a href="README_zh.md"><strong>中文</strong></a>
</p>
<br/>


## Project Description

This project is an open-source project based on [Ollama App](https://github.com/JHubi1/ollama-app), with secondary development and modifications.

- Only supports the iOS platform. For other platforms, please visit [Ollama App](https://github.com/JHubi1/ollama-app).

- Since "Ollama" and the "Ollama Icon" are registered trademarks, we use "GetOAI" and the "GetOAI Icon" for publication on the App Store.

- This project is not an official Ollama project.


## App Store

> Search for **GetOAI** on the App Store

[![Download on the App Store](https://developer.apple.com/assets/elements/badges/download-on-the-app-store.svg)](https://apps.apple.com/us/app/getoai/id6752573799)


## Connect to Ollama

1. Start Ollama on a computer or server reachable from your iPhone. Install a chat model on that host.
2. Tap **Connect to Ollama** and enter the server address, for example `http://192.168.1.100:11434`. On a physical phone, `localhost` points to the phone itself. Allow local network access when prompted.
3. For an authenticated server, use the key button to add JSON headers such as `{"Authorization":"Bearer YOUR_TOKEN"}`. The app verifies `/api/tags` before saving. Re-enter credentials when changing hosts.
4. Return to the chat and select a model at the top. Vision models can accept photos. Model downloads use storage on the Ollama server.

Use a trusted HTTPS endpoint. The app checks certificates. For connection problems, check the hostname, certificate chain and device trust settings. Limit plain HTTP to trusted local testing. Headers are kept in app preferences and excluded from chat exports.

## Chats and backups

- Stream answers, expand reasoning, stop generation and retry interrupted replies even after reopening a chat. A failed retry preserves the previous partial answer. Remote Markdown images load on tap.
- Search the sidebar by title or model. Unsent text drafts are saved on this device. Restarting restores the last chat and input. Changing the host or importing a backup clears existing drafts, which are excluded from exports. Copy an answer without the reasoning, or long-press a text message to edit it. Double-tap a user message to remove it and all later messages. The app asks for confirmation by default.
- Enable voice in Settings and grant microphone and speech recognition access when prompted. The voice settings screen can open iOS Settings if access was denied.
- Export a JSON backup before importing. **Import replaces all current chats** after validating the file. Existing exports remain compatible. Store backups privately because they can contain messages, reasoning and images.

## Settings and updates

- System prompts save after typing, leaving the page, or backgrounding. Model keep-alive changes require confirmation, and cancelling preserves the original setting.
- On iOS, About opens the GetOAI App Store page and supports manual update checks. Automatic checks are off by default. When enabled, successful results are cached per region for 24 hours.
- Automatic voice listening checks foreground state and permissions again. Downloads can be cancelled by closing the client request. The Ollama server manages already downloaded files.

## Development

Use macOS, Xcode, an iOS simulator, CocoaPods and Flutter 3.29.0. Builds using the iOS 27 SDK target iOS 15 or later. Older SDKs keep the project's existing iOS 12 deployment setting.

The initial dependency installation needs access to Pub, GitHub and CocoaPods. Run these commands from the repository root.

```sh
flutter doctor
flutter pub get
flutter gen-l10n
flutter analyze --no-pub
flutter test --no-pub
flutter build ios --simulator --debug --no-pub
flutter devices
flutter run -d <device-id>
```

The tests use mocked HTTP and platform APIs and run without an Ollama server. For physical devices, configure signing in `ios/Runner.xcworkspace`. Check local network permission, microphone access, audio playback, camera capture and file export on a real device before release.
