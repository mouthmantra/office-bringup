# Findings

What we learned bringing Microsoft 365 (Click-to-Run, build 16.0.20326) up on Wine,
in the order it matters when setting up a new machine. Dated where it matters.

## The Wine we build, and why

- **Base:** Valve's Proton Wine, bleeding-edge branch, commit `66fd96e3`
  (Proton `373b001c`, experimental-bleeding-edge-11.0-487819-20261205).
- **Soda layer:** `wine/soda-replay.patch`, Soda's wine-tkg userpatches (Bottles'
  Soda runner, 11.0-39-experimental) replayed onto that base with
  `tools/apply-userpatches.sh`, minus the patches listed in `tools/soda-skip.txt`.
  Conflicts were resolved by hand during the replay, which is why the result is
  published as one patch rather than as a recipe.
- **Our patches:** `patches/series`, applied in order on top.

Why not just one of them: plain bleeding-edge has none of the Windows Runtime pieces
Office needs (Windows.UI.Composition, WAM, DispatcherQueue, Direct2D and font fixes).
Soda has them, but its own Wine base hung Word with clicks passing through the window.
The replay gives Soda's features on the newer base.

`tools/build-wine.sh` rebuilds the exact source tree, generated files included, from
those three inputs (verified byte for byte on 2026-12-06), then builds the runner.

## Our patches

| Patch | What it fixes |
|---|---|
| `msxml3-node-xml-inherited-namespaces` | Office install error 30088-45: `IXMLDOMNode::get_xml` dropped namespace declarations inherited from ancestors. |
| `msxml3-xsd-pattern-unicode-escapes` | Office install error 30175-45: App-V schemas use `\uXXXX` in `xs:pattern`, which libxml2 rejects. |
| `ntdll-debugger-breakin-skip-loader` | The debugger break-in thread skips the loader, so winedbg can attach to a process whose loader lock is stuck (used to diagnose hangs). |
| `mshtml-optical-zoom-dpi` | Office's sign-in page was ~5x too large on HiDPI: IE zoom levels are relative to 96 DPI, Gecko already scales by DPI. |
| `onlineid-microsoft-account-device-code` | Microsoft-account sign-in without Soda's macOS identity bridge (see below). The name is historical. |
| `winex11-office-layered-children` | Office's layered child windows (ribbon, document, status bar) go inside their top-level X window instead of being override-redirect root windows; fixes a lock inversion. |
| `winex11-wm-class-process-name` | Outside Steam, WM_CLASS is the program name (`winword.exe`) instead of `steam_proton`, so GNOME matches windows to their launchers. |

`patches/unused/` holds four patches written for plain bleeding-edge before the Soda
replay (CalculatePopupWindowPosition, CoRegisterActivationFilter, SetFileShortNameW,
FindPackagesByPackageFamily). Soda has its own versions; `tools/office-api-check.c`
tests whichever is built.

## Microsoft-account sign-in

Office signs consumer accounts in through WAM (`windows.security.authentication.onlineid`):
client `00000000480728C5` (the v2 endpoint only accepts its GUID form,
`00000000-0000-0000-0000-0000480728c5`), authority `consumers`, scopes such as
`service::ssl.live.com::MBI_SSL_SHORT openid profile`, request properties
`api-version` and `oauth2_batch=1`.

- **Interactive:** a WebKitGTK window (`sign_in_unix.c`: embedded Python with
  `gi` WebKit2 4.1 and Gtk 3) runs login.live.com's authorization-code flow (PKCE +
  state) to `https://login.live.com/oauth20_desktop.srf`, and catches the code before
  that page loads. Needs `python3`, PyGObject and the WebKit2GTK 4.1 typelib on the
  machine (they're in Bottles' GNOME runtime).
- **Tokens:** GNOME Keyring through libsecret (`dlopen`), schema
  `org.winehq.Soda.Identity`, every item scoped by attribute `prefix` = the canonical
  WINEPREFIX. A copy of a prefix at another path can't read or clear the original's
  tokens, and signs in afresh.
- **Silent:** a v2 refresh accepts the login.live.com refresh token and returns
  `client_info`; `live_refresh` is the fallback.
- **Error 649k9** right after a successful sign-in: login.live.com replies have no
  `client_info`, and OneAuth keys accounts by `home_account_id` = `<oid>.<tid>`.
  Fixed by synthesizing it (`make_client_info()`: base64url `{"ver":"1.0","uid":oid,"utid":tid}`).
- **Dead ends:** device code on v2 (AADSTS70000), device code on login.live.com
  (invalid_grant after approval), Wine's mshtml running Microsoft's sign-in page
  (`class extends Event`, no `ErrorEvent`). Redirect pages hide the code
  (`?removed=true`, nativeclient phishing warning); don't design flows that ask users
  to copy a redirect address.
- Trace with `WINEDEBUG=+onlineid`.

## No caret, broken menus: Office's composition renderer (2026-12-06)

Once Office is **signed in and licensed**, its AirSpace layer draws through
Windows.UI.Composition (`Windows.UI.Composition.Core.CompositorController`), on
Windows 10 too. Soda's windows.ui only stubs it. Symptoms: no text caret, buggy context
menus, extra typing lag, tens of thousands of `fixme:ui:composition_*` /
`sprite_visual_*` log lines, and Office hang reports (`Unhandled exception 0xe0000002`
from an APC in mso30win32client; Word survives them). Every run before the license was
accepted used D3D swapchains, which is why Word looked fine at first.

**Fix:** registry key
`HKCU\Software\Microsoft\Office\16.0\Common\Graphics\EnableWinCompBackEnd`, DWORD
`_all` = 0. Mso40UIwin32client.dll opens that key and reads `_all` (and per-app
values); only 1 enables. Office then uses D3D swapchains again.

- Log check: `grep -c 'fixme:ui:'` should be about 0, `grep -c DiscardView1` above 0.
- Didn't work: overriding the server flag `Microsoft.Office.AirSpace.UseWinCompInWin32`
  through `ExperimentConfigs\ExternalFeatureOverrides\word`, deleting the cached
  `ExperimentConfigs\Ecs\word`, or unregistering the CompositorController class (Office
  then falls back to a slow GDI-copy path, `dxgi_surface_GetDC`).
- Windows 11 mode (build 22000) was the worst case before the fix (more composition
  features). Windows 11 together with the fix is untested; we run Windows 10 (19045).

## Typing latency

With the D3D path restored plus these, typing "feels good" (user, 2026-12-06):
- `HKCU\Software\Wine\X11 Driver` `UseXIM` = `N`: no round trip through the X input
  method (ibus) per key.
- Office animations off: `HKCU\Software\Microsoft\Office\16.0\Common\Graphics`
  `DisableAnimations` = 1, and `HKCU\Control Panel\Desktop` `UserPreferencesMask`
  byte 4 bit 0x02 cleared (`30,00,02,80,10,00,00,00`).
- ntsync on (`/dev/ntsync`).

That was measured with Wine's own D3D (wined3d). DXVK also passes a hidden Word test
on this build (Vulkan swapchains, no errors); its typing feel is untested.

`tools/bottles-setup.sh` writes all of these, and stores them in the bottle as a
Bottles registry rule ("Office on Wine", re-applied after component changes).

## Bottles

- Bottles is the Flatpak `com.usebottles.bottles`, GNOME 50 runtime (glibc 2.42).
  Our build needs at most GLIBC_2.38 and is pure WoW64 (no 32-bit Unix libraries).
  Missing from the runtime: `libdrm_amdgpu` (amd_ags_x64 only) and `libpcsclite`
  (winscard only); Office uses neither.
- Any folder in `runners/` is a runner; Bottles runs its `bin/wine` and locks
  `winemenubuilder.exe`. `make install` output (no `include/`) plus wine-mono in
  `share/wine/mono` is enough.
- Desktop entries go through GNOME's DynamicLauncher portal ("Add Desktop Entry", the
  user confirms). `StartupWMClass` is the lowercase exe name, which is why
  `winex11-wm-class-process-name` matters. Files open through the document portal
  (`--file-forwarding`), so double-clicking a .docx works without broad file access;
  Office's own Open/Save dialogs only see what the sandbox can see
  (`flatpak override --user --filesystem=xdg-documents com.usebottles.bottles`).
- Bottles keeps a bottle's user folders as plain folders, not links to ~/Documents.
- The ICU 68 DLLs must be copied into the bottle, not symlinked: paths outside the
  sandbox aren't visible.
- Pitfalls with `flatpak run` against a running bottle: see `docs/handoff-2026-12-05.md`.

## PowerPoint

- The startup "out of memory" error seen on plain bleeding-edge never appeared in 13
  hidden starts on the merged build (signed in, licensed): Soda's patches most likely
  fixed it.
- One start crashed: App-V (`AppvIsvSubsystems64.dll`) called its saved "original
  NtClose" pointer while it was still NULL, a race with its ntdll file-API hooks
  (NtQueryAttributesFile, NtQueryFullAttributesFile, NtQueryDirectoryFile,
  NtSetInformationFile, NtClose). Not fixed.
- Force-killing PowerPoint on its Start screen twice triggers "The Start screen closed
  unexpectedly..."; the counter is under `PowerPoint\Resiliency\StartupItems`.
- **Open (2026-12-06):** in the Bottles bottle, after signing in and accepting the
  license, PowerPoint shows a completely black window and can't get past it.

## Testing practices

- Office windows on a headless Weston with Xwayland (`weston --backend=headless
  --xwayland`), with a watchdog that stops Wine after a fixed time; never on the
  user's own display without asking.
- Disable `winebrowser.exe` in tests (`WINEDLLOVERRIDES=winebrowser.exe=d`), unset
  `WAYLAND_DISPLAY`, `GDK_BACKEND=x11`: otherwise URL opens reach the real browser.
- Try registry or prefix changes on a btrfs reflink copy of the prefix
  (`cp -a --reflink=always`): instant, and the keyring scoping above keeps the real
  sign-in safe.
- Office writes its alerts through `ReportEventW` ("Microsoft Office 16 Alerts");
  `WINEDEBUG=+eventlog` shows their text.
