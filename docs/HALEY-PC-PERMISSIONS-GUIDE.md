# Restore Haley's PC-only Android permission after a reset

Use this only on your own Android phone and the Haley build you installed. The helper restores **Secure settings** (WRITE_SECURE_SETTINGS), the permission Haley declares that cannot be turned on through an ordinary Android permission prompt. It does not turn on the features that use the permission.

On the phone, open **Haley > Permissions > Guided setup > PC permission guide**. The dialog points back to this guide. On the PC, this guide and Restore-HaleyPcPermission.ps1 are together in the Project Haley folder. In a source checkout, look in docs/ and tool/, respectively.

## Review first (no phone required)

Open PowerShell in the folder with the script. This preview does not launch ADB, even if a phone is connected:

    .\Restore-HaleyPcPermission.ps1 -DryRun

Pick the package shown in the phone's setup dialog. The normal build uses com.hymlockgroves.haley. To preview the development build:

    .\Restore-HaleyPcPermission.ps1 -DryRun -Package com.hymlockgroves.haley.dev

For the older migration build, use com.local.haley.jarvislocalarmqa7. Do not guess the package or run this against an unfamiliar APK.

## Restore the grant

1. Unlock the phone. Turn on USB debugging in Android Developer options, connect with USB, and approve the USB prompt on the phone. Keep just the intended Android phone connected.
2. Run the same command with -Apply instead of -DryRun. Use -Adb with the path to your existing adb.exe if it isn't on PATH. The script rejects missing or multiple USB devices, an app that isn't installed for the primary Android user, and a build that doesn't declare this permission.
3. In Haley, check that **Secure settings** shows as allowed. Leave feature switches off unless you want those features. Unplug the phone and turn off USB debugging when you're finished using it.

The script does not install an app, enable accessibility, change account access, grant microphone or files permission, or start wireless debugging. Those permissions still use their own Android screens. If Android rejects the grant, check the package and USB prompt rather than granting anything broader.
