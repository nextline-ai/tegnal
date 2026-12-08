# Flathub packaging

Flathub builds TEGNAL from source, offline. These files describe that build:

- `flatpak-flutter.yml`: the manifest people edit. [flatpak-flutter](https://github.com/TheAppgineer/flatpak-flutter)
  turns it into `work.nextline.tegnal.yml` and `generated/` (the Flutter SDK and every pub package as
  pinned, checksummed sources), which is what Flathub actually builds.
- `foreign.json`: turns off flatpak-flutter's built-in handling of `sqlite3`, which would fetch
  prebuilt libraries.
- `sqlite3-system-library.patch`: makes the Flatpak build use the runtime's SQLite instead. It is a
  patch rather than a change in this repository because `flutter test` needs package:sqlite3's own
  library: the test runner doesn't link the system one.

The submission itself lives in the Flathub repository (`flathub/work.nextline.tegnal`, once
accepted): the generated manifest, `generated/`, `foreign.json`, and `shared-modules` (git
submodule, https://github.com/flathub/shared-modules) for LuaJIT.

## Building a release

On Linux (or WSL) with `flatpak`, `flatpak-builder` and Python 3:

```sh
# 1. Tag the release in this repository and put the tag and its commit in flatpak-flutter.yml.
# 2. Generate the offline manifest (in a checkout of the Flathub repository holding these files).
git clone https://github.com/TheAppgineer/flatpak-flutter.git ~/flatpak-flutter
python3 ~/flatpak-flutter/flatpak-flutter.py --app-pubspec flutter flatpak-flutter.yml
# 3. Build, install and lint the way Flathub does.
flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
flatpak install --user -y flathub org.flatpak.Builder
flatpak run --command=flathub-build org.flatpak.Builder --install work.nextline.tegnal.yml
flatpak run --command=flatpak-builder-lint org.flatpak.Builder manifest work.nextline.tegnal.yml
flatpak run --command=flatpak-builder-lint org.flatpak.Builder repo repo
flatpak run work.nextline.tegnal
```

Every release also needs a new `<release>` entry in `../work.nextline.tegnal.metainfo.xml`.

## Permissions

| finish-arg | Why |
| --- | --- |
| `--share=network` | Connected sites, chat, translation, Google Drive sync |
| `--socket=wayland`, `--socket=fallback-x11`, `--share=ipc`, `--device=dri` | Window and GPU rendering (Flutter, libmpv) |
| `--socket=pulseaudio` | Video sound |
| `--talk-name=org.freedesktop.secrets` | Site sign-ins in the keyring where the desktop has no Secret portal |

No file system access: folders and files are opened through the file chooser portal. Secrets go
through the Secret portal where there is one, otherwise straight to the keyring.
