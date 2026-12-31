# Display profiles in LFA

`lfa display` switches a Linux desktop between a phone-sized layout and an
external-monitor layout. It updates Xft DPI, cursor size, fonts, panel
scaling, and window/GTK themes together, so a desktop stays usable when the X
screen changes between a phone display and DeX or a similar external display.

This is desktop configuration, not a display server. LFA still uses display
`:1` and the Termux:X11 or VNC backend you already selected.

## Commands

```bash
lfa display status -i ubuntu                 # configured profile, live geometry, watcher
lfa display detect -i ubuntu                 # read geometry and suggested profile
lfa display profile phone -i ubuntu          # phone DPI, panel, fonts and cursor
lfa display profile desktop -i ubuntu        # desktop DPI, panel, fonts and cursor
lfa display profile auto -i ubuntu           # follow the live geometry
lfa display profile toggle -i ubuntu         # switch phone <-> desktop
lfa display dpi 144 -i ubuntu                # force a DPI (72-384) and apply it
lfa display apply -i ubuntu                  # re-apply the stored profile
lfa display watch on|off|status -i ubuntu    # geometry watcher for auto mode
```

`-i NAME` is optional when only one distribution is installed. `--json` is
accepted on `status`, `detect`, `profile`, and `apply`. A profile survives
restarts: the saved host state is under
`~/.config/linux-for-android/display/<instance>.conf`, and `lfa start --desktop`
(or a desktop chosen from the start menu) applies it once the guest display is up.

## Geometry rules

The guest helper reads the live screen through `xdpyinfo` (falling back to
`xrandr`). The profile suggestion is:

- width at least 1366 or height at least 900: **desktop**
- anything smaller, such as a 1280x720 phone screen: **phone**

Automatic DPI is 192 for the phone profile. For desktop the height picks the
value: 144 at 2000 px or taller, 120 at 1400 px or taller, and 110 otherwise
(for example 1920x1080 or 1366x768). A forced DPI overrides these values and
must be between 72 and 384.

| Setting | Phone | Desktop |
|---|---|---|
| Xft / XFCE DPI | 192 | 144 / 120 / 110 by height |
| Cursor size | 32 | 24 |
| UI font | Sans 11 | Sans 9 |
| Window title font | Sans Bold 11 | Sans Bold 9 |
| Panel size / icon | 40 / 32 | 30 / 20 |
| Window and GTK theme | theme with an xfwm4 component | same preference |

## What the guest helper changes

The helper is `lib/lfa-display-guest.sh`. It runs inside the guest through
`proot-distro login`, writes only user configuration, and never needs root.

- **`~/.Xresources`** gets a marked block managed by LFA containing
  `Xft.dpi`, antialiasing/hinting/rgba, and `Xcursor.size`. Lines outside the
  `! >>> LFA display profile` / `! <<< LFA display profile` markers are
  preserved. When a display is available it runs `xrdb -merge` on the file.
- **XFCE** is detected through `xfconf-query`. The helper sets
  `xfconf-query -c xsettings -p /Xft/DPI`, `/Gtk/CursorThemeSize`,
  `/Gtk/FontName`, `/Gtk/ThemeName`, `/Net/ThemeName`, and
  `xfconf-query -c xfwm4` title font and theme. Every existing
  `/panels/panel-N/size` and `/panels/panel-N/icon-size` property in
  `xfconf-query -c xfce4-panel -l` is scaled, so multi-panel layouts work.
- **LXQt** is used when LXQt is detected (or XFCE is absent and LXQt config
  files exist). `~/.config/lxqt/panel.conf` size/iconSize and the `[Qt]`
  `font` line in `lxqt.conf` are updated, and
  `~/.config/environment.d/90-lfa-display.conf` gets `QT_FONT_DPI` and
  `XCURSOR_SIZE` for the next session.
- **Theme selection** chooses a theme that has an `xfwm4` directory (for
  example `Default` or `Adwaita`) and only writes GTK theme keys if a
  `gtk-3.0` directory exists too.

Detection order for the desktop manager is `XDG_CURRENT_DESKTOP`, a live
`xfconf-query` session, LXQt config files, then `lxpanel`/`mate-panel`. With
no display or no supported manager the helper still writes the files, so the
next session picks them up.

## Auto mode and the watcher

`lfa display profile auto` applies the profile that matches the current
geometry. When display `:1` is live, LFA starts a background watcher inside
the guest (`lfa-display-guest.sh watch`). It checks the geometry every two
seconds and re-applies the profile when RandR/X geometry changes. The watcher
stops on `lfa display watch off`, on logout, or when a manual `phone` or
`desktop` profile is selected. If no display is running yet, LFA reports that
the watcher was not started and prints the `watch on` command to run after the
desktop starts.

## DeX and external displays: the honest limit

Some Android devices keep the guest X screen at its original phone resolution
when DeX or an external monitor is connected. LFA cannot make Android resize
Termux:X11 from inside the guest. In that case `auto` still follows whatever
geometry the guest actually sees, and a manual switch always works:

```bash
lfa display profile desktop -i ubuntu
# or a specific scale
lfa display dpi 120 -i ubuntu
```

If the X screen itself changes after connecting the monitor, run
`lfa display detect -i ubuntu` to see what the guest sees, or leave `auto` on
so the watcher updates DPI and panel scale.

## LXQt and XFCE notes

Existing applications generally read `Xft.dpi` and `Xcursor.size` when they
start, so restart a running toolkit application if it does not pick up a
switch. XFCE panel changes apply through `xfconf-query`; LXQt reads its panel
and font files on the next session, while `environment.d` variables apply to
newly started sessions. Non-LFA lines and files are left alone, and `lfa
display` does not install packages or change the X server.

## Troubleshooting

- `Display profile for ...: phone (resolved phone, DPI , geometry none)` or
  `geometry=none` means the guest helper could not query `:1`. Check that the
  desktop is running and that `xdpyinfo` works inside the guest.
- `Display watcher not started: display :1 is not running` is expected before
  a desktop starts. Run `lfa display watch on -i NAME` after the desktop starts,
  or simply start the desktop: `lfa start --desktop` applies the stored profile
  automatically.
- `lfa display dpi` refuses values outside 72-384. Use a value in that range.
- On DeX with a fixed X resolution, use a manual `phone`/`desktop` profile or
  `dpi N`; see the limit above.
- After editing `~/.Xresources` manually, re-run `lfa display apply -i NAME`
  or `xrdb -merge ~/.Xresources` inside the guest. The LFA block is
  regenerated and other lines stay intact.

See [TROUBLESHOOTING.md](TROUBLESHOOTING.md#display-profiles) for the wider
display troubleshooting flow.
