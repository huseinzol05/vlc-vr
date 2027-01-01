# vlc-vr

Watch VR180 and 360 video in VLC on a normal Mac screen. A VR180 file looks
like two bulging half spheres in VLC; this plugin shows the scene as if you
stood in it, and the keyboard turns your head.

![Left: a fisheye VR180 file in plain VLC, two round pictures. Right: the same file with vlc-vr, looking a little to the right.](docs/before-after.png)

Left: the file in plain VLC. Right: with vlc-vr, after pressing →.

| Key | Does |
| --- | --- |
| ← → ↑ ↓ | look around (tap for a small step, hold to keep turning) |
| Shift + arrows | the same, faster |
| + / - (or Page Up / Page Down) | zoom in / out |
| 0 (or Home) | look straight ahead again |
| V / Shift + V | next / previous layout, the last one is Off |
| B | other eye |

Dragging with the mouse works too. Keys with Command, Option or Control stay
VLC's own, so Command + Option + ← → still seeks and Command + ↑ ↓ changes
the volume. With a flat video only V does something.

## Layouts

180 side by side, 180 side by side fisheye (round pictures), 180 top/bottom,
180 mono, 180 mono fisheye, 360 mono, 360 top/bottom, 360 side by side.

The layout is guessed from the spherical tags in the file, from the shape of
the picture and from words in the file name, such as `180`, `360`, `VR`,
`SBS`, `LR`, `TB`, `fisheye` or `MKX200`. When the guess is wrong or there is
nothing to go by, press V until it looks right, or pick the layout in
VLC > Extensions > VR Video.

## Install

Needs VLC 3.0 for macOS and the Xcode command line tools.

    make install      # make uninstall takes it all away again

VLC.app is not changed. The plugin goes to `~/Library/Application Support/vlc-vr`
and a login item sets `VLC_PLUGIN_PATH`, so a VLC 3.0 update keeps it.

Dummy videos to try it with (needs ffmpeg, numpy and pillow):

    scripts/make-dummy.py ~/Movies/vr-dummy

## How it works

Lua extensions cannot change the picture or see keys in VLC, so this is a
native video output, based on VLC's own OpenGL output. The picture stays on the
GPU, with hardware decoding, and is wrapped on the inside of a half sphere (or
a sphere). `src/vrview.m` holds the view and the keys, `src/vr_mode.c` guesses
the layout, and the meshes are in `src/opengl/vout_helper.c`.

VLC options: `--vr-mode` (0 guess, 1 off, 2 to 9 a fixed layout) and
`--vr-speed` (degrees per second, 70).

## Limits

- One eye at a time: this is for a flat screen, not for a headset.
- No HDR tone mapping. An HDR video that is not recognised as VR keeps VLC's own
  output, and then V does nothing. Put `180` or `360` in the file name.
- VLC 4 has other plugin interfaces and needs a port.

## License

LGPL 2.1 or later, like VLC. `src/vrview.m` and `src/opengl` come from VLC
3.0.24 by the VLC authors and VideoLAN, with changes. This project is not made
or endorsed by VideoLAN.
