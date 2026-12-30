# Haley privacy policy (updated Dec 27, 2026)

This policy covers Haley 0.1.1-dev, an early development release. It is not legal advice.

## The short version

- Haley runs on your phone. Your voice, messages, files, memory and conversations are processed on the phone.
- Haley does not require a Haley account, include ads, or operate its own analytics or tracking service. The developer does not receive your account data or conversations. Services you choose to connect have their own privacy policies.
- Online features are off by default. You can turn them on in Settings; each connected feature also has its own controls. Paired PC sync follows its own connection settings.
- A phone without an on-device chat model needs a connected provider for open conversation and model-based planning. Downloaded Opus-MT language packs can translate on the phone. If you allow online translation, Haley follows your model order and may send the text to your provider even when a suitable pack is installed.
- Every Android permission is asked for when the feature that needs it is first used. You can turn each one off in Android's settings, and Haley keeps working without it.

## What stays on the phone

- **Memory.** What you ask Haley to remember is encrypted with a key held in Android's Keystore. It is saved only after you say yes.
- **Conversations, notes, lists, drafts, recordings, and generated pictures, sounds and documents.** These stay in Haley's private storage, or in a folder you chose.
- **Voice.** Speech recognition, the wake word and Haley's voice run on the phone. Audio is not saved unless you ask Haley to record, with one exception: while "Learn my wake word from use" is on (it is on unless you turn it off), Haley keeps a short recording, the 2.5 seconds up to the wake, of each wake so she can learn how you say her name: up to 200 real wakes and 200 false wakes for each wake word, the oldest replaced. A recording of a false wake can hold other people's voices or the television. These recordings are locked with a key that stays inside the phone, are never backed up, shared or sent anywhere, and are deleted when you press "Delete recorded clips" (Settings, Wake phrase, Training, Statistics), when you turn that learning off or reset it, and, for a wake word of your own, when you change that word.
- **Backups.** Android backup and device-to-device transfer are turned off for Haley's data.

## What can leave the phone, and only when you turn it on

| Feature | What is sent | To whom |
|---|---|---|
| Online hearing (when an OpenAI or xAI key is connected) | The recording of what you said to Haley, so the service can write it down | The service you connected |
| Online answers (an online model you configure) | Your request, and the screen or tool state the step needs. Memory is not sent unless you turn on memory sharing. | The provider you chose and entered a key for |
| Translation, when you allow online translation and Haley reaches the online model in your selected order, either first or after an earlier model cannot provide a usable answer | The text to translate | The same provider |
| Web search, weather, news, places, commute | The search words or place | The service named in Settings |
| Model and voice downloads | A request for the file | Hugging Face, or Haley's own release page. Every file is checked by size and SHA-256 |
| Smart home | Commands to your own hub | Only a local network address you entered |
| Google account (when you connect one) | Haley has no account of her own; this links your Google account. Google's external browser sign-in page asks you to allow full access to Gmail and Drive, and read-only access to YouTube. Haley receives tokens, not your Google password; refresh tokens are sealed on the phone. An account connected through older Android sign-in needs your explicit sign-in again; it is not deleted automatically. Your search words and file names go to Google when you ask about Gmail, Drive or YouTube, and an email or file goes only after your yes | Google |
| Microsoft or other email account (when connected) | Microsoft uses its browser sign-in; other mail providers use the mail credentials you enter. The provider receives searches and requests for mail, and sends messages after your confirmation. Account credentials are sealed on the phone | Your chosen provider |
| PC and phone link (after you pair a PC) | What Haley remembers, the history of memory changes and the settings the link shares, kept in step between your devices and sealed end to end. This sync follows the link's own settings, not the Online features switch; unpair the PC to stop it. When the devices can't reach each other directly, traffic passes through a relay server, which sees the devices' network addresses but can't read the content | Your own devices; the iroh relay servers run by n0, unless you set your own |
| Telegram (when you pair your bot) | The anti-theft photo when the watch is armed; and, when you ask from your paired Telegram chat, a task's result, which can include a screenshot of the phone | Telegram, to your own chat, through the bot token you entered |
| Fall check (when on) | A text saying you may have fallen, sent after one minute with no answer | The contact you chose |
| Links you open, maps, messages you send | Whatever you send, through your own apps | The app you chose |

API keys you enter stay in encrypted storage on the phone and are never shown to the model.

## Turning things off

- **Everything online:** turn off **Online features** in Settings, Permissions. Haley then stops starting requests for features governed by that switch, including sending anti-theft photos to Telegram (the watch still takes its photo on the phone; disarm it to stop that). Paired PC sync follows its own settings (unpair to stop it), and your local smart home hub can still be reached. Other apps you open use their own connections.
- **What Haley remembers:** Settings, Memory and privacy, Manage. Delete one item, or Clear everything. You can also say "forget ..." or "forget everything".
- **Choices Haley learned** (for example that "my photos" means the gallery): when Haley asks which one you mean, your answer is kept once Haley can confirm it opened, and saying "no, I meant ..." changes it. Choices from before may be offered as suggestions until you pick again. They are listed on the same memory page, where you can forget each one; turning off **Learn my choices** pauses learning and using them without deleting anything. Saying "forget what my photos means" works too. Nothing is learned while the phone is locked.
- **An Android permission** (microphone, camera, contacts and the like): turn it off in Android's settings for Haley. The feature that needs it stops and says so.
- **Special access** (Screen Control, notification access, display over other apps, all-files access): turn it off in Android's special app access settings. Haley loses that ability until you turn it back on.
- **Backups:** a backup is made only when you ask for one, sealed with your passphrase, and kept in Haley's own folder until you share it.

## Permissions and why

- **Microphone; foreground service (microphone).** Voice, the wake word, and listening in the background when you turn it on.
- **Notifications.** Reminders, results, and the notice shown while Haley listens.
- **SMS (read, receive, send).** Reading your texts aloud. Sending a text only after Haley reads it back and you say yes.
- **Contacts (read, write).** Calling or texting by name. Writing only when you ask to save a contact.
- **Phone (calls, answer, phone state).** Calling, answering and hanging up when you ask.
- **Camera.** Live camera, document scans and photos.
- **Location (coarse, fine, background).** Location answers, commute and places when you ask. In the background, only for what you set up: place reminders, Studio workflows that start when you arrive at or leave a place, and precise location in the sensor record if you turn it on. Android asks for background location separately.
- **Calendar (read, write).** Reading your day, and adding, changing or removing an event when you ask for it (or Android's own form, when the calendar needs it). Your calendar may sync through your own account.
- **Music, video and files** (media, all-files access, an approved folder). Finding and opening your files, and the studio.
- **Accessibility (screen control).** Acting in other apps when you ask. It never types into password fields and never taps Android's permission or install dialogs.
- **Notification access.** Reading notifications and email previews for the digest.
- **Display over other apps.** The floating bubble.
- **Modify system settings, secure settings, Do Not Disturb, alarm.** Brightness, ringtones, Do Not Disturb, alarms and timers when you ask.
- **Usage access, installed-apps list, delete-package request.** Opening apps by name, app usage answers, and opening Android's own uninstall screen.
- **Internet, network state, local network.** Online features when on, model downloads, and your smart home hub.
- **Physical activity, step count (Health Connect), Bluetooth, nearby Wi-Fi devices, ultra-wideband.** The sensor readings you turn on, such as steps and walking, and finding your own nearby devices. Readings stay on the phone.
- **Screen and sound capture.** Recording other apps' sound uses Android's own capture prompt. Screen Control reads and screenshots the screen through accessibility, without a new prompt each time, only while Screen Control is on.
- **Install and query apps.** Installing an app file you chose or named, after you confirm. With Haley's own shell connected (Wireless debugging or Shizuku) she can install it directly; otherwise Android's installer asks. Also finding apps by name.
- **NFC, vibrate, wake lock, battery exemption, Shizuku.** Device features you turn on, and keeping wake listening alive.

## Children

Haley is not directed at children.

## Contact and changes

Changes to this policy are listed in the release notes, with the source for each release. For questions, open an issue at https://github.com/Hymlock/project-haley/issues.
