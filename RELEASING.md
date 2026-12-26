# Releasing

Other people can only open a downloaded copy normally if it is signed with a Developer ID certificate and notarized by Apple. That needs a paid [Apple Developer Program](https://developer.apple.com/programs/) membership.

## On your Mac

```sh
xcrun notarytool store-credentials remote-notary
VERSION=0.2.0 MAC_SIGNING_IDENTITY="Developer ID Application: NAME (TEAMID)" \
  NOTARY_PROFILE=remote-notary scripts/release.sh
```

The disk image and its checksum appear in `out/`.

## From GitHub

Create an environment called `release`, limit it to `v*` tags and require your approval. Add the variable `MAC_SIGNING_IDENTITY` and these secrets: `DEVELOPER_ID_P12_BASE64`, `DEVELOPER_ID_P12_PASSWORD`, `NOTARY_API_KEY_P8`, `NOTARY_API_KEY_ID`, `NOTARY_API_ISSUER`. Pushing a tag such as `v0.2.0` runs the tests, then builds a draft release to check and publish.

## Before publishing

- Install the disk image on a Mac that has never run Remote and pair a real iPhone.
- Check that another user on the tailnet is refused.
- Turn on private vulnerability reporting in the repository settings.
- Consider a name and icon that cannot be mistaken for an OpenAI product.
