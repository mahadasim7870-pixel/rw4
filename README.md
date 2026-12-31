# Redmi Watch Installer

An iPhone and iPad app (iOS 17+) that signs in to your Mi Account, connects to your Redmi Watch 4 over
Bluetooth LE and installs `.rpk` apps. Independent project, not affiliated with Xiaomi.

**Status:** tested against a simulated watch only. It has not been confirmed on a physical Redmi Watch 4.
If it fails, copy the connection log (⋯ › Connection log, or the button on the failed sync screen).

## Get the IPA

Open **Actions › Build unsigned iOS IPA**, open the newest run and download `RedmiWatchInstaller-unsigned-IPA`.
Unzip it, then sign and install it with SideStore or Sideloadly using your own Apple ID
(a free Apple ID needs a refresh every 7 days).

## Use

Close Mi Fitness, keep the watch awake and close, then: Next › sign in › choose your watch › Install.

Never commit pairing keys, certificates, private keys or passwords.

## Licence

AGPL-3.0. See [ACKNOWLEDGEMENTS.md](ACKNOWLEDGEMENTS.md).
