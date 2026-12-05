# A talking face for the AI call (Type Swift)

Researched 2026-12-05. Goal: besides the voice, an avatar whose face moves
with what the model says: the face first, maybe a body later (driven by the
face only). Phone: iPhone XR (A12, 3 GB RAM), iOS 18.

## The idea: audio → blendshapes → a rigged face

Models like [NeuroSync](https://github.com/JoPmt/NeuroSync) turn speech
audio into per-frame weights of facial blendshapes named as in Apple ARKit /
Live Link Face (`jawOpen`, `mouthFunnel`, `eyeBlinkRight`…): numbers, not
geometry. A character with the matching morph targets (shape keys) moves
when the app sets those weights every frame. Text → TTS → audio → face is
the same path: the face follows the sound, not the text.

## Server or phone

**Server (works, the way NeuroSync is built).** NeuroSync is a local API
(audio in, frames out) and a player that drives the face. In this app the
model's speech reaches the phone (GPT-Live → phone), so:

- the phone forwards only the model's voice to the server (24 kHz PCM16,
  ~48 KB/s; no notes, not the owner's voice);
- the server returns frames: 52–68 floats at 60 fps (~15 KB/s, ~3 KB/s as
  bytes), each tagged with its offset in the audio;
- the phone plays the voice and, each screen frame, applies the frame for
  the sample now playing; barge-in drops audio and frames together;
- cost: server latency (~0.2–0.4 s with chunking): delay the voice or let
  the face lag, and a GPU server. NeuroSync's weights are 942 MB (~230 M
  parameters): `convaitech/NEUROSYNC` on Hugging Face (moved there from
  `AnimaVR/…`), MIT per its card (AnimaVR's page said CC BY-NC earlier).
  `JoPmt/NeuroSync` is a 2024 fork of a fork.

**On the phone.**

| Option | What | Size / speed | Licence | Fit |
|---|---|---|---|---|
| NeuroSync | seq2seq transformer, 61 + 7 emotion outputs, 60 fps | 942 MB fp32 | MIT (card) | too big for 3 GB RAM |
| [wav2arkit_cpu](https://huggingface.co/myned-ai/wav2arkit_cpu) (Feb 2026) | wav2vec2-base-960h + LAM Audio2Expression fused, 16 kHz → 52 ARKit @ 30 fps | 402 MB fp32 (the card's "1.8 MB" is the graph; weights are in `.onnx.data`); ~45 ms per audio second on a desktop CPU | Apache-2.0 | **best candidate** |
| [LAM Audio2Expression](https://huggingface.co/3DAIGC/LAM_audio2exp) | the base of wav2arkit; streaming model | 373 MB | Apache-2.0 | server (GPU) in OpenAvatarChat |
| [NVIDIA Audio2Face-3D](https://developer.nvidia.com/blog/nvidia-open-sources-audio2face-animation-model) | regression v2.3 / diffusion v3.0, streaming, ARKit blendshapes | — | NVIDIA Open Model License; SDK MIT | needs an NVIDIA GPU: server only |
| DSP lip sync ([uLipSync](https://github.com/Gamekozo/uLipSync), [wLipSync](https://github.com/mrxz/wLipSync)) | MFCC → vowel → mouth shapes | trivial CPU | MIT | mouth only; any language |
| OVRLipSync | 15 visemes | — | Oculus | docs list Windows/macOS only; App Store rejected its iOS dylib |

Measured on the Mac (M1, ONNX Runtime 1.24.4 CPU, macOS `say` Milena
Russian, 10.6 s): wav2arkit takes 171 ms per audio second on one thread,
86 ms on two, 56 ms on four. A12's big cores are slower than M1's, so on
the XR expect ~150–300 ms per audio second on CPU: real time. Streaming in
0.5 s steps without context differs from the whole-utterance run by 0.008
on average (max 0.32 at chunk edges); with 1 s of context, 0.006. On
Russian it moves mostly `mouthLowerDown*` (to 0.75), `mouthUpperUp*`,
`mouthShrugUpper`, `mouthPucker`; `jawOpen` stays under 0.13.

## Rendering on the iPhone

A 3D model with ARKit-named blendshapes (52 morph targets). Each display
frame: the voice's playback time → the matching vector of 52 weights →
weights by name; blinks, eye saccades and a little head sway on top.

- **RealityKit (chosen):** native, SwiftUI `RealityView`; since iOS 18
  `BlendShapeWeightsComponent` / `BlendShapeWeightsMapping` set blendshape
  weights from code; USDZ with UsdSkel blend shapes loads with the
  component.
- SceneKit: `SCNMorpher` is the easiest API, but Apple stopped developing
  SceneKit in 2025.
- WKWebView + three.js (TalkingHead, three-vrm): quickest prototype.
- Unity as a Library (UniVRM, uLipSync): best avatar tooling, heavy to embed
  and fights over the audio session.
- MetaHuman / Unreal: too heavy for the XR.

Where to get a face with the 52 shapes: VRoid Studio (free, anime; 5 vowels
and blink out of the box, "perfect sync" via add-ons), Character Creator
(paid, realistic), Blender + Faceit (52 shapes for any head),
[ICT-FaceKit](https://github.com/USC-ICT/ICT-FaceKit) (MIT, realistic
neutral head with 53 ARKit-style expression shapes, no textures). Ready
Player Me shut down on 2026-01-31 after Netflix bought it.

**Limits:** the face shows only while the app is open and the screen is on;
iOS does not render (or run GPU work) for an app in the background, so on
the Lock Screen the voice goes on and the face stops. A Live Activity cannot
animate. One head at 60 fps is fine for the XR; a body too at moderate
detail; a 30-minute call warms the phone.

## Decisions

- **On the phone, no server:** wav2arkit converted to **Core ML**. ONNX
  Runtime would run the original file, but on 2026-11-18 Microsoft's
  `onnxruntime` and `onnxruntime-swift-package-manager` repositories and
  their binary downloads disappeared (no statement; only third-party
  mirrors of the binaries remain), so the app does not depend on it. Core ML
  ships with iOS and can use the GPU / Neural Engine.
- **RealityKit** with **ICT-FaceKit**'s neutral head as the default face; a
  face of one's own (USDZ with ARKit-named blend shapes) can replace it.
- **Fallback:** when no model frame covers the moment (the first fraction
  of a second of an answer, or no model in the build), the mouth follows
  the loudness of the voice.
- **Testing:** the Simulator for the loop (RealityKit and Core ML run there;
  the Mac's microphone and speakers; use headphones so GPT-Live does not
  hear itself), a wired iPhone XR for speed, heat, echo cancellation and
  the Lock Screen. A "Test the face" button speaks a Russian phrase with the
  system voice through the same path, with no call and no API cost.

Sources: [NeuroSync model](https://huggingface.co/convaitech/NEUROSYNC),
[NeuroSync Local API](https://github.com/marnec/NeuroSync_Local_API),
[wav2arkit_cpu](https://huggingface.co/myned-ai/wav2arkit_cpu),
[LAM_Audio2Expression](https://github.com/aigc3d/LAM_Audio2Expression),
[Audio2Face-3D](https://github.com/NVIDIA/Audio2Face-3D),
[RealityKit BlendShapeWeightsComponent](https://developer.apple.com/documentation/realitykit/blendshapeweightscomponent),
[USDZ blend shapes thread](https://developer.apple.com/forums/thread/766484),
[OVRLipSync iOS App Store issue](https://communityforums.atmeta.com/unity-development-123/since-the-ios-version-of-ovrlip-uses-a-dynamic-library-it-cannot-be-audited-through-the-appstore-73254),
[Ready Player Me shutdown](https://techcrunch.com/2025/12/19/netflix-acquires-gaming-avatar-maker-ready-player-me/),
[ONNX Runtime vanishes from GitHub](https://zeli.app/story/50539610).
