<h1><img src="Resources/nosMac-logo.svg" alt="nosMac logo" width="48" align="center">&nbsp;nosMac</h1>

A native macOS launcher for **NosTale** on Apple silicon Macs.

Allows you to sign in to your GF account, downloads and updates the game, runs it via the wine made for Apple silicon. 

Makes NosTale run at 60FPS+ in compare to CrossOver (or other wine wrappers setups)!

> This project is not affiliated with, endorsed by, or connected to Gameforge in any way.
> Gameforge's Terms of Service do not permit the use of third-party launchers.
> Using nosMac may result in account restrictions or suspension.
> **Use it at your own risk.**

## Gallery

<table>
  <tr>
    <td width="33%" align="center">
      <img src="readme/home.png" alt="Account list and NosTale news"><br><sub>Account list &amp; News</sub>
    </td>
    <td width="33%" align="center">
      <img src="readme/sign-in.png" alt="Gameforge sign-in screen"><br><sub>Sign in to Gameforge</sub>
    </td>
    <td width="33%" align="center">
      <img src="readme/setup.png" alt="First-run setup screen"><br><sub>First-run setup</sub>
    </td>
  </tr>
</table>

## Requirements

- Mac with Apple silicon, macOS 26.4 or later
- To build: Xcode and `brew install mingw-w64`

## Build

```bash
./build.sh
```

## First start

nosMac keeps everything in `~/Library/Application Support/nosMac`. On first start it:

1. Downloads the latest Mach9 Wine release. The download must match the SHA-256 GitHub lists for it,
   and Wine's loader must carry Mach9's Apple developer signature.
2. Installs the Gameforge client components the game needs, using Gameforge's own installer
   (checked against the SHA-512 in Gameforge's version file).
3. Downloads NosTale, or copies an install you already have so only changed files are
   fetched.

Password and session are stored in the macOS Keychain.

## Phoenix Bot

nosMac offers support for the third-party
[Phoenix Bot](https://phoenix-bot.xyz/).

> Phoenix Bot is a third-party tool and is against Gameforge's Terms of
> Service c:
> **Use it at your own risk.**

## Credits

nosMac only works thanks to these projects:

- **[Mach9](https://github.com/athei/mach9)** by Alexander Theißen (zlib): the Wine build nosMac runs
  on. It bundles **[Wine](https://www.winehq.org)** (LGPL), **[FEX](https://github.com/FEX-Emu/FEX)**,
  **[mtld3d](https://github.com/athei/mtld3d)** (Direct3D 9 on Metal) and **DXMT**. Downloaded at
  first start, not included here; its licences are in `wine/share/licenses/`.
- **[GflessClient](https://github.com/hatz2/GflessClient)** by hatz2 (MIT): the Gameforge sign-in flow,
  the game's login pipe protocol, the patch download protocol, and the Gameforge client certificate
  are based on its work.
- **[Chromium Embedded Framework](https://github.com/chromiumembedded/cef)** (BSD): its public C API
  headers describe the interface the NosMall fix hooks into.
- **[Phoenix Bot](https://phoenix-bot.xyz/)** by Hatz: the optional third party tool that nosMac can install and
  launch. Downloaded from the tool site on request, not included here.
- The nosMac logo was generated with help of **ChatGPT**.
- Claude Code provided help with build setup, launcher ui design (utilizing Apple guidelines)

NosTale and Gameforge are trademarks of Gameforge 4D GmbH. nosMac isn't affiliated with Gameforge,
and it doesn't include any game files.
