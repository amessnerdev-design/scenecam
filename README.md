# SceneCam

iPhone camera that reads the scene and sets aperture, shutter and ISO.

Install the unsigned `SceneCam.ipa` from Releases with Sideloadly, then pick a mode at the top: Privacy (Apple Intelligence, on the phone, needs iOS 27) or Better settings (Groq, add a free key in Settings).

Aperture control needs iOS 27 and a lens with adjustable aperture (iPhone 18 Pro main camera).

## Quiet extras

Ask a follow-up after a scene read, get a handheld warning with a faster option where possible, see a small level hint when the phone is tilted, or tap the temporary review button after a shot. Each can be turned off under Extras.

Level and shutter checks run locally in both modes. Privacy uses the on-device Apple model without a cloud fallback. In Better settings, analysis sends a reduced JPEG to Groq only after you request a read, send a question, or tap the Groq review button. Choosing a photo and taking a photo do not send it for analysis. The only camera settings changes from an answer happen when you explicitly apply it.
