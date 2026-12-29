# Haley: store-page wording (itch.io draft)

Draft, Dec 9 2026. The owner approves the final text. Fill in the bracketed items before publishing. Nothing here may claim more than a model licence allows. If a line and a licence disagree, the licence wins.

## Short description
Haley is a voice assistant for Android that works offline by default once you have downloaded the models you use. She hears you, talks back and runs your phone on the phone itself, and needs no Haley account for local use.

## Description
Haley's speech recognition, her voice, and her conversation and planning models run on your phone. Haley sends nothing online unless you turn on Online features. That switch starts off, and you can turn it off again at any time. Apps and accounts you choose to use with her (a music app, a connected mail account) keep their own data practices.

What she can do (each depends on its settings in Haley and on Android permissions; some need special access or a visit to system settings):
- Open apps and settings, control media (including from the lock screen), set alarms and timers, and read your calendar.
- Remember what you tell her, encrypted on the phone: you can see, change and erase these facts on the memory page. She also learns which place you mean ("my photos"); you can view, correct, forget or pause those choices there.
- Read your messages and notifications aloud, and draft replies that you confirm before anything is sent.
- Make pictures, sounds and songs, translate, and describe photos, all offline.
- With Online features on: search, weather and news, plus accounts you connect yourself.

Requirements: installs on Android 8.0 (API 26) or newer on arm64 phones; not every model runs on every phone. RAM and tested devices: [pending]. Free storage for the models you choose (see below).

## Models (separate downloads)
The app does not include the large models. You choose them in Model setup, which shows each model's size and licence before anything downloads. Each file is checked against a pinned SHA-256 hash before Haley uses it.

| Model | What it does | Download | Licence |
|---|---|---|---|
| Gemma 4 E4B (+ picture reader 560 MB) | Conversation, reading pictures | [size from Model setup] | Gemma Terms of Use |
| Nemotron 3.5 Bolt E4B | Planning and tool steps | [size from Model setup] | NVIDIA Open Model License |
| Nemotron Speech 0.6B | Hearing you | 662 MB | NVIDIA Open Model License |
| FLUX.2 klein 4B, Qwen3 4B reader, FLUX.2 VAE | Making and editing pictures | 5.3 GB together | [FLUX.2 klein licence: owner to confirm]; Qwen3 Apache-2.0 |
| SDXS | Quick pictures | 576 MB | CreativeML OpenRAIL++-M (use restrictions apply and pass on to you) |
| Stable Audio Open Small | Sounds | [size] | Stability AI Community License |
| ACE-Step | Songs | [size] | [to confirm] |
| M2M100 418M | Translation | 642 MB | MIT |
| all-MiniLM-L6-v2 | Memory search | 23 MB | Apache-2.0 |

Model licences carry their own conditions. Where a licence restricts use (OpenRAIL++, Stability AI Community License), those conditions apply to you as the user. Haley's GPL-3 licence does not change them.

## Permissions and why
Features depend on their settings in Haley and on Android permissions; some need special access (notification access, accessibility) or a visit to system settings.
- Microphone: to hear you. Haley's own speech recognition runs on the phone.
- Contacts, phone, SMS: to look up, call and text when you ask. Messages are sent only after you confirm.
- Calendar, alarms: to read events and set alarms and timers.
- Notifications access, accessibility and screen control: to read notifications aloud and to press buttons for you when you ask.
- Storage and media: to find, open, play and organise your files.
- Location: weather and "where am I", only when you ask.
- Internet: Online features only, and off until you turn them on.
- Shizuku / ADB (optional): advanced phone control, which you set up yourself.
Full list: [link to the permissions page in the source repository].

## Source and licence
Haley is free software under the GNU GPL version 3. Full source: [GitHub link]. Third-party notices are in the app (About Haley, then Open-source licences) and in the download as NOTICE.

## Donations
Haley is free. A donation is a gift to support development. It does not buy features, support or a licence, and you get the same app either way.

## Privacy
[Link to PRIVACY.md]. In short: offline by default, no Haley account for local use.

## Release checks before publishing (not claims yet)
Verify on the exact release build: no analytics and no ads, the model hashes and the models actually shipped, the licence rows above, the full source URL and the NOTICE file.
