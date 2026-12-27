<p align="right">English | <a href="docs/README.de.md">Deutsch</a></p>

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="images/icon-dark.png">
    <img src="images/icon-light.png" width="128" alt="Queet icon">
  </picture>
</p>

<h1 align="center">Queet</h1>

<p align="center">
  Queet quits an app as soon as you close its last window.<br>
  Window closed, app closed.
</p>

<p align="center">
  <a href="https://github.com/zzuuuiii/Queet/releases/latest/download/Queet.dmg"><b>Download Queet</b></a> (DMG, macOS 14 or later, Apple silicon and Intel)
</p>

<p align="center">
  <img src="images/settings.png" width="45.6%" alt="Queet settings">
  <img src="images/right-click.png" width="51.4%" alt="Right-clicking an app in the Finder with “Quit App”">
</p>

## How it behaves

- Minimized windows and windows on other desktops or in full screen keep the app open.
- When an app is just starting or an Open dialog appears, Queet waits a little longer. Apps that swap windows while loading are not quit by accident.
- Apps that only hide themselves when closed are quit as well.
- With ⌘Q an app is really gone. If it keeps running invisibly afterwards or restarts itself in the background, Queet quits the rest too.
- Queet never touches menu bar apps and background programs. The Finder always stays open.

## Quit App via right-click

To delete an app that is still running in the background, right-click the app in the Finder, then choose “Quit App”. Queet first quits it normally and, if it hangs, forcefully, together with everything of it that is still running. “Quit and Move to Trash” puts it straight into the Trash afterwards.

If an app shows a save dialog, Queet waits until you have decided.

## Installing

1. Download `Queet.dmg` and drag Queet into the Applications folder.
2. Open Queet. Because Queet is not notarized by Apple, macOS blocks the first launch. Then click “Open Anyway” under System Settings > Privacy & Security.
3. Allow Queet under Accessibility. That is the only way Queet can see when a window closes.

After that, Queet starts at every login by itself and runs invisibly. If it crashes or another program kills it, it starts again on its own. If you open Queet again, the settings appear: switch it on and off, set the delay and choose apps that should never be quit.

Queet is available in English and German and follows the system language (including the per-app language setting). If the system language is neither, Queet uses English.

Queet updates itself: once a day it looks for a new version and installs it quietly in the background. With the settings open, you can also check right away via the menu Queet > Check for Updates.

## Privacy

Queet sends no data anywhere and has no account. The only network request is the update check, which asks GitHub once a day for the latest release. To turn it off: `defaults write com.zzuuuiii.queet auto-update -bool false`.

## Building

```sh
./build.sh                # build and install into /Applications
./build.sh --no-install   # build only, also creates Queet.dmg
```

Needs Xcode 26 or later. Without a certificate the app is signed ad hoc and doesn’t update itself. Releases are built and signed on GitHub (`.github/workflows/release.yml`).

## License

GPL-3.0
