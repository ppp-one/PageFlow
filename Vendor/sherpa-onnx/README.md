# sherpa-onnx (local voice models for Read Aloud)

Read Aloud can use a voice model that runs on this Mac (Kokoro, Piper). The
model is run by sherpa-onnx, an open-source speech library:
https://github.com/k2-fsa/sherpa-onnx

Nothing from sherpa-onnx is stored in this repository. Run

    scripts/fetch-sherpa-onnx.sh

to download the prebuilt static libraries (`lib/`) and the C header
(`CSherpaOnnx/include/c-api.h`) of the pinned release. The script checks the
SHA-256 of both files. `Package.swift` links the libraries when they are
present and defines `LOCAL_VOICE_MODELS`. Without them the app builds as
before, with the Mac's own voices only.

## Why version 1.13.8

Version 2.x no longer contains eSpeak NG. It finds the sounds of a word in a
word list, and it skips a word that is not in the list. A document has many
such words (names, technical terms), so 2.x drops them. Version 1.13.8 is the
last release that can say any word.

## Licences

- sherpa-onnx: Apache-2.0
- ONNX Runtime: MIT
- piper-phonemize: MIT
- eSpeak NG: GPL-3.0-or-later. This matters if you give the built app to
  other people: an app that contains eSpeak NG must then follow the GPL.
  For a build that stays on your own Mac it has no effect.
