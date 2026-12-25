# SideStore sign-in fix for LiveContainer

Builds **LiveContainer+SideStore** with a small add-on that keeps Apple ID sign-in working in the built-in SideStore.

Each build takes the official [LiveContainer](https://github.com/LiveContainer/LiveContainer) nightly IPA and adds one library, `SignInFix.dylib`. Nothing else is changed. Download it from [Releases](../../releases/latest).

## What it fixes

| Error at sign-in | Cause (December 2026) | What the add-on does |
|---|---|---|
| `503 Service Temporarily Unavailable` | Apple rejects a client string that says `macOS;` | rewrites it to `Mac OS X;` |
| `-20970` "account information was entered incorrectly" | Apple rejects a password request that names no app | adds SideStore's own name to it |
| `-29004` "environment mismatch" | Apple refuses most new anisette identities | finds an accepted one on the phone |

Apple changes its sign-in rules without notice. These fixes work against the rules of 25 December 2026 and may need updating later.

## Install

First time, with [iloader](https://iloader.app) on a computer:

1. Download `LiveContainer+SideStore-SignInFix.ipa` from the latest release.
2. In iloader, import the IPA and install it over your current LiveContainer with the same Apple ID. Don't delete the old app first.
3. Place the pairing file.
4. Open SideStore. If you are signed out, a message says it is looking for an identity. Wait for "Found one" (usually 1 to 5 minutes).
5. Connect LocalDevVPN and sign in.

If you are already signed in, nothing is searched and nothing changes.

## Updating, without a computer

1. On the iPhone, download the IPA from the latest release.
2. In SideStore → My Apps, tap **+** and pick the IPA. Keep the app extensions.

Do not install updates offered by the official LiveContainer source: they don't contain this fix.

## Automatic refresh

In Shortcuts, create a personal automation that runs when you open an app you use every day: connect the VPN, then run **Refresh All Apps**. Refresh needs Wi-Fi and an unlocked phone.

If the apps expire anyway, you need a computer once more to reinstall (same Apple ID, don't delete the app).

## If sign-in fails again

- `-29004`: in SideStore → Settings, tap **Reset adi.pb**, close LiveContainer completely and open SideStore again. It searches for a new identity.
- Anything else: stop after one or two tries. Repeated attempts can lock an Apple ID. Open an issue with a screenshot and the version shown at the bottom of Settings.

## Privacy

- Your Apple ID and password go only where SideStore already sends them. The add-on never reads the password.
- The identity search uses made-up addresses. It talks to Apple and to the public anisette server `new.ani.sidestore.io`.
- No identity, account or key is stored in this repository or in the releases.

## Build

Releases are built by [GitHub Actions](.github/workflows/signin-fix.yml), daily and on demand. A new release appears only when the official nightly or the add-on changes.

```sh
signinfix/tests/run.sh         # offline tests (macOS)
signinfix/tests/run.sh live    # also finds a real identity through Apple
```

## Credits and license

This is a fork of LiveContainer, under the same [AGPL-3.0 license](../LICENSE). The bundled SideStore is [LiveContainer/SideStore](https://github.com/LiveContainer/SideStore) (AGPL-3.0). The app-name fix follows [SideInstaller](https://github.com/FrizzleM/SideInstaller), and the identity provisioning follows [AnisetteKit](https://github.com/mahee96/AnisetteKit). The add-on's source is in this folder.
