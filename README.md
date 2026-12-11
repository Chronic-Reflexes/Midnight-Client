# Midnight Client

Client-side scripts for the Midnight Black Ops III (BOIII) Zombies server.

## Install / update / play

1. Download **[Midnight-Client.bat](https://github.com/Chronic-Reflexes/Midnight-Client/raw/main/Midnight-Client.bat)** (put it anywhere, e.g. your desktop).
2. Double-click it.

Every time you run it, it:

- updates itself if there is a newer launcher,
- finds Black Ops 3 (or asks for the folder that has BlackOps3.exe; drag the folder onto the .bat works too),
- downloads `boiii.exe` from [Ezz-lol/boiii-free](https://github.com/Ezz-lol/boiii-free/releases) if it is missing,
- installs or updates the Midnight scripts in `<Black Ops 3>\boiii\`, backing up anything it replaces in `boiii\_client_install_backup\`,
- starts BOIII (press N within 5 seconds to skip).

The installed version is in `boiii\midnight_client.json`. `manifest.json` here is the latest version.
