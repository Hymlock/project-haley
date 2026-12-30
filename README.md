# Haley

**A free voice assistant for Android that does most of her work on your phone.**

Based on [Jarvis (PrivateAgent)](https://github.com/AbuZar-Ansarii/Jarvis) by AbuZar Ansarii. See [NOTICE.md](NOTICE.md) and the preserved [upstream Jarvis README](docs/upstream/README-jarvis.md).

> **Early development release (0.1.1-dev).** Haley works, but she is young. Expect rough edges, missing pieces and changes between versions. Please report problems in [Issues](https://github.com/Hymlock/project-haley/issues).
>
> **0.1.1-dev replaces 0.1.0-dev.** Some phones, such as the RedMagic, could close 0.1.0-dev while its offline chat model was loading; that is fixed on our RedMagic test phone. Haley now marks herself to Android as a game, so some phones may list her as one. Install 0.1.1-dev over the old version; don't uninstall first.

Haley runs your phone by voice. You can ask her to call, text, set reminders and alarms, find files, open apps or change settings. She can read text from pictures, translate, and remember what you tell her. In the Full download she can also make pictures and sounds. Both downloads can open and edit Word/Excel and OpenDocument text/spreadsheets (in testing; Android 12 or newer and Android System WebView 98 or newer). Presentation editing is partial and in testing on both editions. Her hearing and speech run on the phone. **Online features** are off until you turn them on, and you can turn them off again at any time. Downloads you choose, and actions that open other apps, have their own steps.

## Use her by voice, from anywhere

**Voice is Haley's main control.** After a one-time setup, you don't have to open her app: say her name from your home screen or over another app, and for most requests the answer comes back on a small card while you stay where you are. Her wake word and hearing run on the phone, so starting her works offline; online jobs still need the internet.

**How to start her**

- **Say "Haley".** **Setup:** first-run setup asks for the microphone, notifications, unrestricted battery use, and Haley as the phone's default assistant. Once those are done, saying "Haley" works from Home and over other apps, and her notification shows while she listens, with Pause and Turn off buttons. *If she doesn't answer:* check that **Background wake** is on in her wake phrase settings (once turned off, it stays off until you turn it back on), and after a restart, open Haley once. She then listens from any screen while the phone is unlocked. Listening with the screen off or locked is a separate switch, off by default, and uses more battery; private things such as your files, pictures and memory still need you to unlock (in testing). Say the request in the same breath: *"Haley, open the calculator."* You can choose your own wake phrase there too (in testing; changing it starts her wake learning over).
- **Hold Home** once Haley is the phone's default assistant (Android Settings, Apps, Default apps, Digital assistant app). On gesture navigation, use your phone's assistant gesture or button; this varies by phone. *(In testing.)*
- **Type**, if you'd rather be quiet: on her card, or in the app.

The Quick Settings tile **"Haley listening"** pauses the wake word and turns it back on; if listening was fully off, it opens Haley so Android lets her start. *(In testing.)*

With follow-up listening on, you can keep talking for a short while after she answers, without her name. Say *"Stop listening"* to end the conversation; the wake word stays on. To pause the wake word itself, say *"Pause background listening"* (or *"Turn off the wake word"*; *"Start listening"* turns it back on while she's listening), or tap Pause in her notification (then Start listening to resume).

**Things to try**

| Say | What happens | Needs |
|---|---|---|
| "Haley, open the calculator" | Opens the app, without opening Haley first. | Nothing extra |
| "What can I do on this screen?" | Lists the actions on the screen in front of you; then say the one you want. | Screen control (accessibility), Android 11 or newer, in testing |
| "What can you do?" | A spoken overview of her skills. | In testing |
| "Turn on the flashlight" | Flashlight on or off. | Nothing extra |
| "What time is it in Beijing?" | World clock, offline. | Nothing extra |
| "What's 15 percent of 80?" | Quick sums, offline. | Nothing extra |
| "What's on my calendar tomorrow?" | Reads your day. | Calendar permission |
| "Remember that the gate code is 4412" | Saves it, encrypted on the phone. Ask later: "What's the gate code?" | Nothing extra; she may ask you to confirm |
| "Set a timer for 10 minutes" | Starts a timer (in your Clock app where supported). | In testing |
| "Text Sam that I'm running late" | Drafts it and reads it back; sends only on your yes. | Contacts and SMS permission, in testing |
| "What's on my screen?" | Reads out what's on the screen. | Screen control (accessibility), in testing |
| "Type hello world" | Types your words into a box you tapped first, in another app. | Screen control (accessibility), in testing |
| "Make a picture of a green rabbit" | Draws it on the phone. | Full and a picture model |
| "Undo that" | Undoes the last thing she did, or says plainly that it can't be undone. | In testing |

Not sure what to say? Ask *"What can I do on this screen?"* or *"What can you do?"* wherever you are, then *"What else?"* for more. The [voice guide](https://hymlock.github.io/haley/voice/) has examples of supported voice commands, grouped by what you want to do, and the [field guide](https://hymlock.github.io/haley/#features) on the website has something to say for every ability, labelled **Working**, **In testing** or **Planned**.

- No Haley account is required; no ads or developer-operated analytics or tracking service. Connected third-party services have their own privacy policies.
- **Memory learning is on by default.** Haley learns from your conversations so she can help you better. What she remembers is encrypted on your phone, and you can see it, change it and erase it. Explicit named facts can be saved and recalled locally without a chat model; some automatic learning may need a compatible model.
- **Online features** are off until you turn them on. When they are on, each online service Haley uses for you (an online model, a web search, a translation service and so on) receives the data that request needs, such as your question or the text to translate.
- Some models are included in the download; optional models are separate downloads. Each model has its own licence, which Haley shows before you download one.

Website: https://hymlock.github.io/haley/ ([privacy](https://hymlock.github.io/haley/privacy/), [terms](https://hymlock.github.io/haley/terms/), [credits](https://hymlock.github.io/haley/credits/)).

## Downloads

Haley is for **Android only**. The PC companion in `pc/` is not part of these releases.

| Download | For |
|---|---|
| **Haley Full, 64-bit** (`haley-0.1.1-dev-full-arm64.apk`) | Phones with a 64-bit (arm64-v8a) processor and Android 8 or newer. Includes the local engines for offline chat, pictures and sounds, and the Office engine. Office editing needs **Android 12 or newer** and Android System WebView 98 or newer; presentation editing is partial and in testing. |
| **Haley Lite, 32-bit** (`haley-0.1.1-dev-lite-armv7.apk`) | Phones that run 32-bit (armeabi-v7a) apps on Android 8 or newer, such as older or budget phones where the 64-bit build won't install. Lite has **no offline chat, picture, sound or song engine**. It includes Office text/spreadsheet editing in testing and presentation editing (partial and in testing); Office needs **Android 12 or newer** and Android System WebView 98 or newer. She still hears, speaks and reads text on the phone, and translates offline with downloadable Opus-MT language packs. |

Not sure which your phone has? Try Full first: if Android says the app isn't compatible with your phone, use Lite.

Both are in [Releases](https://github.com/Hymlock/project-haley/releases), with a `SHA256SUMS` file to check them and the complete source for that version. Android 8.0 or newer is required.

## Permissions

Features ask for the permissions they need when you use them; Android may also ask during setup. Some features also need special access you turn on yourself: accessibility, notification access, and Shizuku or wireless debugging for advanced phone control. The privacy policy (on the website, and in the app under Settings, About Haley) lists what each feature uses and where any data goes.

## Building from source

Haley is a Flutter app with native Android code. [BUILDING.md](BUILDING.md) is the build guide: the tools you need, how to get and stage each external bundle the Gradle build reads, and how to rebuild the native libraries from the pinned source archives. [SOURCES.md](SOURCES.md) lists the native libraries with their upstream source, version, licence, patch and hash; the Office engine's source is a separate archive on each release. Models are not part of the source; each keeps its own licence.

## Licence

Haley is free software under the **GNU General Public License, version 3 only** (GPL-3.0-only, [LICENSE](LICENSE)).

Haley is based on [Jarvis (PrivateAgent)](https://github.com/AbuZar-Ansarii/Jarvis) by AbuZar Ansarii, used under the MIT License. Its copyright and licence notice are kept in full in [NOTICE.md](NOTICE.md) and in the app (Settings, About Haley).

See About Haley, [legal/](legal/) and the [credits page](https://hymlock.github.io/haley/credits/) for third-party notices. Office source and notices are included in the separate corresponding source materials. Downloadable models keep their own licences. Where a model licence restricts use, those conditions apply to you as its user, and Haley's GPL does not change them.

## Supporting Haley

Haley is free. A donation is a gift to support development. It doesn't buy features or support, and you get the same app either way.

Made by Hymlock Groves.
