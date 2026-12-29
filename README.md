<a id="readme-top"></a>

<!-- PROJECT SHIELDS -->
[![CI][ci-shield]][ci-url]
[![Release][release-shield]][release-url]
[![Contributors][contributors-shield]][contributors-url]
[![Forks][forks-shield]][forks-url]
[![Stargazers][stars-shield]][stars-url]
[![Issues][issues-shield]][issues-url]
[![MIT License][license-shield]][license-url]



<!-- PROJECT LOGO -->
<br />
<div align="center">
  <a href="https://github.com/Nat1anWasTaken/hark">
    <img src="images/logo.svg" alt="Hark logo" width="96" height="96">
  </a>

  <h3 align="center">Hark</h3>

  <p align="center">
    Type or speak a prompt anywhere on your Mac, and send it to your coding agent.
    <br />
    <br />
    <a href="https://github.com/Nat1anWasTaken/hark/releases/latest"><strong>Download »</strong></a>
    <br />
    <br />
    <a href="https://github.com/Nat1anWasTaken/hark/issues/new">Report Bug</a>
    &middot;
    <a href="https://github.com/Nat1anWasTaken/hark/issues/new">Request Feature</a>
  </p>
</div>



<!-- TABLE OF CONTENTS -->
<details>
  <summary>Table of Contents</summary>
  <ol>
    <li>
      <a href="#about-the-project">About The Project</a>
      <ul>
        <li><a href="#built-with">Built With</a></li>
      </ul>
    </li>
    <li>
      <a href="#getting-started">Getting Started</a>
      <ul>
        <li><a href="#prerequisites">Prerequisites</a></li>
        <li><a href="#installation">Installation</a></li>
        <li><a href="#building-from-source">Building from source</a></li>
      </ul>
    </li>
    <li>
      <a href="#usage">Usage</a>
      <ul>
        <li><a href="#keys">Keys</a></li>
        <li><a href="#profiles">Profiles</a></li>
        <li><a href="#speech">Speech</a></li>
        <li><a href="#files">Files</a></li>
      </ul>
    </li>
    <li><a href="#roadmap">Roadmap</a></li>
    <li><a href="#contributing">Contributing</a></li>
    <li><a href="#license">License</a></li>
    <li><a href="#contact">Contact</a></li>
    <li><a href="#acknowledgments">Acknowledgments</a></li>
  </ol>
</details>



<!-- ABOUT THE PROJECT -->
## About The Project

Hark is a menu bar app for macOS. Press <kbd>⌥</kbd> <kbd>Space</kbd> and a prompt bar opens over whatever you're doing. Type into it, or hold the shortcut and talk, then press <kbd>↩</kbd>. The app you came from stays in front.

What happens to the prompt is up to a *profile*, which is a shell command that gets your text in `$PROMPT`. A profile can:

* open the command in a terminal window, as the included Claude Code profile does
* show the command's output in the bar
* talk to an agent over the [Agent Client Protocol][acp-url] (ACP), so the bar can ask for your permission, complete the agent's slash commands and continue an earlier conversation

If you close the bar while an agent is working in it, it shrinks into a small ball. Click the ball to get the bar back.

Hark's interface is in Traditional Chinese only for now.

<p align="right">(<a href="#readme-top">back to top</a>)</p>



### Built With

* [![Swift][Swift-badge]][Swift-url]
* [![macOS][macOS-badge]][macOS-url]
* [![XcodeGen][XcodeGen-badge]][XcodeGen-url]

The bar is written in AppKit and the settings in SwiftUI. There are no third-party package dependencies.

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- GETTING STARTED -->
## Getting Started

### Prerequisites

* macOS 26 or later
* The command-line tool for each profile you want to use, such as `claude`, `pi` or `opencode`. Hark finds it through the `PATH` of your login shell.

### Installation

1. Download `Hark.zip` from the [latest release][release-url] and open it.
2. Drag **Hark** to Applications and open it. macOS blocks it the first time, because the app isn't notarized by Apple.
3. Go to **System Settings → Privacy & Security**, scroll down and choose **Open Anyway**.

An ear appears in the menu bar. Press <kbd>⌥</kbd> <kbd>Space</kbd> to open the bar. macOS asks for the permissions Hark needs, such as the microphone, when you first use them.

### Building from source

You need Xcode with the macOS 26 SDK or later (CI uses Xcode 27) and XcodeGen.

1. Install XcodeGen.
   ```sh
   brew install xcodegen
   ```
2. Clone the repo.
   ```sh
   git clone https://github.com/Nat1anWasTaken/hark.git
   cd hark
   ```
3. Build the app, signed ad hoc so that you don't need the project's certificate. The script prints the path of the finished app.
   ```sh
   Scripts/build.sh Release CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO
   ```

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- USAGE EXAMPLES -->
## Usage

### Keys

| Keys | What they do |
| --- | --- |
| <kbd>⌥</kbd> <kbd>Space</kbd> | Open or close the bar |
| Hold <kbd>⌥</kbd> <kbd>Space</kbd> | Dictate until you let go |
| <kbd>↩</kbd> | Send the prompt |
| <kbd>⇧</kbd> <kbd>↩</kbd> | Start a new line |
| <kbd>↑</kbd> / <kbd>↓</kbd> | Go through earlier prompts |
| <kbd>→</kbd> | Accept the suggested rest of an earlier prompt |
| <kbd>/</kbd> | Complete a command (ACP profiles) |
| <kbd>⌘</kbd> <kbd>↩</kbd> | Allow what the agent is asking for, once |
| <kbd>⌘</kbd> <kbd>.</kbd> | Stop the run |
| <kbd>esc</kbd> | Close the bar |

You can change the two <kbd>⌥</kbd> <kbd>Space</kbd> shortcuts in the settings and add more, each with its own profile. A shortcut can be a key combination, a double or triple press, a hold, or a sequence of keys. Shortcuts made only of modifier keys, such as pressing <kbd>⌘</kbd> twice, need the Input Monitoring permission.

### Profiles

Hark starts with profiles for Claude Code (in a terminal, or replying in the bar), Pi and OpenCode. The Claude Code terminal profile is the default. You can edit them in the settings or as JSON5 files in `~/.config/hark/profiles`.

This one shows the output of a command in the bar:

```json5
{
  name: "Pi",
  cwd: "~",
  run: 'pi -p -- "$PROMPT"',
}
```

And this one talks to an ACP agent:

```json5
{
  name: "OpenCode",
  cwd: "~",
  run: "exec opencode acp",
  protocol: "acp",
  sessionTimeout: 60,
}
```

| Field | Meaning |
| --- | --- |
| `name` | The name shown in Hark. Required. |
| `run` | The shell command to run. Required. The prompt is in `$PROMPT`; with ACP it's sent to the agent instead. |
| `cwd` | The folder to run in. Defaults to `~`. |
| `openWith` | A command that opens `$COMMAND`, an executable file, in a terminal. Without it, output is shown in the bar. Can't be used with ACP. |
| `shell` | Full path of an sh-compatible shell. Defaults to `/bin/bash`. |
| `protocol` | `"acp"` if `run` starts an ACP agent. |
| `sessionTimeout` | Minutes after your last message during which a new one continues the same conversation. Without it, or at `0`, every prompt starts a new one. ACP only. |

With `sessionTimeout` set, send `/new` or `/clear` to start a new conversation early.

### Speech

By default, dictation uses the transcriber built into macOS, and the audio stays on your Mac. macOS downloads the speech model the first time you use it.

You can choose another service in the settings. Your audio is then sent to that service:

* Alibaba Cloud, AssemblyAI, Azure Speech, Cartesia, Deepgram, DeepInfra, ElevenLabs, Gemini, Gladia, Google Cloud, Groq, Inworld, Meta, Mistral, OpenAI, OpenRouter, Rev.ai, Soniox, Speechmatics, Together AI, xAI
* your own OpenAI-compatible server, such as speaches, LocalAI, vLLM or whisper.cpp

API keys are stored in the macOS Keychain. If you don't enter one, Hark looks for the service's environment variable in your login shell, such as `GROQ_API_KEY`.

### Files

| Path | Contents |
| --- | --- |
| `~/.config/hark/settings.json` | Settings, without API keys |
| `~/.config/hark/profiles/*.json5` | Profiles |
| `~/Library/Application Support/Hark/history.json` | Your last 200 prompts, which you can clear in the settings |

If `XDG_CONFIG_HOME` is set in Hark's environment, it's used in place of `~/.config`.

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- ROADMAP -->
## Roadmap

See the [open issues][issues-url] for proposed features and known issues, and the [changelog](CHANGELOG.md) for what has changed.

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- CONTRIBUTING -->
## Contributing

Bug reports, ideas and pull requests are welcome. To change the code:

1. Fork the project.
2. Create a branch (`git checkout -b feat/my-feature`).
3. Make your change and run the tests with `Scripts/test.sh`.
4. Commit it with a [Conventional Commits][conventional-commits-url] message (`git commit -m 'feat(bar): add my feature'`). Release Please uses these messages for the version number and changelog.
5. Push the branch (`git push origin feat/my-feature`) and open a pull request.

The app itself is in `App`. Everything it's built on is in the Swift package `Packages/HarkKit`:

| Modules | What they do |
| --- | --- |
| `BarUI` | The prompt bar |
| `RunCore`, `RunStdout`, `RunACP` | Running prompts, as plain commands or through ACP |
| `Launch` | Profiles, launch scripts and the login shell's environment |
| `Hotkeys` | Global shortcuts |
| `STTCore`, `STTProviders`, `Audio` | Dictation and the speech services |
| `HarkConfig` | Settings, profile files, prompt history and the Keychain |

### Top contributors:

<a href="https://github.com/Nat1anWasTaken/hark/graphs/contributors">
  <img src="https://contrib.rocks/image?repo=Nat1anWasTaken/hark" alt="Top contributors" />
</a>

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- LICENSE -->
## License

Distributed under the MIT License. See [`LICENSE`](LICENSE) for more information.

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- CONTACT -->
## Contact

Nat1anWasTaken - [@Nat1anWasTaken](https://github.com/Nat1anWasTaken)

Project Link: [https://github.com/Nat1anWasTaken/hark](https://github.com/Nat1anWasTaken/hark)

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- ACKNOWLEDGMENTS -->
## Acknowledgments

* [Agent Client Protocol][acp-url]
* [Best-README-Template](https://github.com/othneildrew/Best-README-Template)
* [Shields.io](https://shields.io)
* [contrib.rocks](https://contrib.rocks)

<p align="right">(<a href="#readme-top">back to top</a>)</p>



<!-- MARKDOWN LINKS & IMAGES -->
[ci-shield]: https://img.shields.io/github/actions/workflow/status/Nat1anWasTaken/hark/ci.yml?branch=main&style=for-the-badge&label=CI
[ci-url]: https://github.com/Nat1anWasTaken/hark/actions/workflows/ci.yml
[release-shield]: https://img.shields.io/github/v/release/Nat1anWasTaken/hark?style=for-the-badge
[release-url]: https://github.com/Nat1anWasTaken/hark/releases/latest
[contributors-shield]: https://img.shields.io/github/contributors/Nat1anWasTaken/hark.svg?style=for-the-badge
[contributors-url]: https://github.com/Nat1anWasTaken/hark/graphs/contributors
[forks-shield]: https://img.shields.io/github/forks/Nat1anWasTaken/hark.svg?style=for-the-badge
[forks-url]: https://github.com/Nat1anWasTaken/hark/network/members
[stars-shield]: https://img.shields.io/github/stars/Nat1anWasTaken/hark.svg?style=for-the-badge
[stars-url]: https://github.com/Nat1anWasTaken/hark/stargazers
[issues-shield]: https://img.shields.io/github/issues/Nat1anWasTaken/hark.svg?style=for-the-badge
[issues-url]: https://github.com/Nat1anWasTaken/hark/issues
[license-shield]: https://img.shields.io/github/license/Nat1anWasTaken/hark.svg?style=for-the-badge
[license-url]: https://github.com/Nat1anWasTaken/hark/blob/main/LICENSE
[Swift-badge]: https://img.shields.io/badge/Swift-F05138?style=for-the-badge&logo=swift&logoColor=white
[Swift-url]: https://www.swift.org
[macOS-badge]: https://img.shields.io/badge/macOS-000000?style=for-the-badge&logo=apple&logoColor=white
[macOS-url]: https://developer.apple.com/macos/
[XcodeGen-badge]: https://img.shields.io/badge/XcodeGen-147EFB?style=for-the-badge&logo=xcode&logoColor=white
[XcodeGen-url]: https://github.com/yonaskolb/XcodeGen
[acp-url]: https://agentclientprotocol.com
[conventional-commits-url]: https://www.conventionalcommits.org/en/v1.0.0/
