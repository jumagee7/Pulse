# Pulse

Pulse is a Flutter Android music and video player styled after the supplied
crimson-on-obsidian Stitch screens and crimson waveform logo.

## Run

```shell
flutter pub get
flutter run
```

Build an installable release APK with `flutter build apk --release`.

## Device media

- Pulse scans Android MediaStore for music and video already stored on the
  device. It does not import, copy, or delete media.
- Android 13 and later use separate audio and video media permissions. Older
  Android versions use the legacy read-storage permission. Grant access when
  prompted, or enable it in Android app settings and rescan.
- Audio plays in the background with Android playback notifications,
  lock-screen controls, queue navigation, seeking, shuffle, and repeat.
- Device videos are listed on the **Videos** tab and play in the in-app video
  player.
- Liked songs and playlists are saved by Pulse; clearing collections does not
  change files on the device.
