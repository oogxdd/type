# A talking face for the AI call (Type Swift)

Researched 2026-12-05; **implemented 2026-12-06 on `feat/ios-ai-call`,
checked in the Simulator (Test the Face) and on the XR (lip model speed;
the call is heard on the XR since the audio fix of the same day). Then the
room (light, shadow, backdrop) and a textured head (Rocketbox), checked in
the Simulator.** Goal: besides the voice, an avatar whose face moves with what the
model says: the face first, maybe a body later (driven by the face only).
Phone: iPhone XR (A12, 3 GB RAM), iOS 18. How it is built:
[Implementation](#implementation).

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
  Since 2026-12-06 the default is a textured Rocketbox head (MIT), in a lit
  room: see [Implementation](#implementation).
- **Fallback:** when no model frame covers the moment (the first fraction
  of a second of an answer, or no model in the build), the mouth follows
  the loudness of the voice.
- **Testing:** the Simulator for the loop (RealityKit and Core ML run there;
  the Mac's microphone and speakers; use headphones so GPT-Live does not
  hear itself), a wired iPhone XR for speed, heat, echo cancellation and
  the Lock Screen. A "Test the face" button speaks a Russian phrase with the
  system voice through the same path, with no call and no API cost.

## Implementation

Settings → AI call → **Show the Face** opens `AICallScreen`: the head,
Call / Hang Up, **Test the Face**, and a menu to use a USDZ face of one's own
(copied to `Application Support/TypeSwift/avatar.usdz`) or the built-in one.

| File | Role |
|---|---|
| `AvatarFace.swift` | `FaceShapes` (ARKit's 52 names in wav2arkit's order; a mesh's `browInnerUpLeft` is driven by ARKit's `browInnerUp`). `AvatarFace`: places the model's speech on the speaker's timeline, resamples it to 16 kHz, runs the lip model, answers `now()` with 52 weights. |
| `AvatarView.swift` | `AvatarStage`: RealityKit `ARView` (`.nonAR`), loads the head, a camera framing head and shoulders; the room (below); each frame: weights from `AvatarFace`, blinks (2–5.5 s), glances, smoothing, a slow head drift and a slight lean while talking; writes `BlendShapeWeightsComponent`. |
| `AICallScreen.swift` | The screen; `AvatarRehearsal` (Test the Face: `AVSpeechSynthesizer` Russian voice → its own player → the same `AvatarFace`); `AVAudioPlayerNode.currentSample`. |
| `AICallAudio.swift` | `attach(_ face:)`; each chunk of the model's speech goes to the face with the player's position before it is queued; barge-in flushes the face; the face's clock is the player's position minus output latency. |
| `AICall.swift` | `AICall.face`: the screen's face, attached to the call in progress and to calls that start while it is open. |

**The room.** Image-based light from `Room.hdr` (Poly Haven's "Photo Studio
Loft Hall", 1K, exposure −0.6), a warm key light from the upper left that
casts the only shadow (nose, chin on neck), a weak fill, and a spot rim from
behind on the window side. Behind the head, `Backdrop.jpg` (the same room,
blurred) on an unlit plane that follows the camera and covers the screen
without stretching; a gradient at the bottom hides the bust's cut edge and
keeps the buttons readable. Camera: 30° field of view, the bust about 65% of
the screen's height.

**Hair.** Rocketbox's hair, brows and lashes are cards with an opacity mask.
Two RealityKit 18 quirks: with an `opacityThreshold` (in the USD file or set
in code) it drops the mask and draws the cards opaque; blended, it keeps
their highlights where they are clear, and the hair looks like sheets of
glass. So the file has no threshold, and after loading `dullHair` takes the
highlights off every blended material with an opacity texture (specular 0,
roughness 1).

**Timeline.** A chunk starts at `max(player position, end of queued
speech)`. Speech after a pause over 0.3 s starts a new run (fresh context);
a shorter gap is filled with silence. The player restarts at zero on
barge-in, and so does the face.

**Lip model.** Windows of 1 s at 16 kHz: 0.5 s already read (context) and
0.5 s new → 15 new frames at 30 fps, interpolated per screen frame. The
first window of a run has silence as context. When no audio has come for
0.15 s, the tail (under 0.5 s) is read padded with silence, and read again
if more comes. Until a frame exists the mouth follows loudness
(`jawOpen`, `mouthLowerDown*`, `mouthUpperUp*`). Core ML with
`computeUnits = .all`, on a serial queue; loaded when the screen opens.

**Only on screen.** When the app leaves the foreground the screen detaches
the face (no Core ML, no drawing in the background); the call goes on.

**Assets (not in git):** `apps/ios/scripts/prepare-avatar.sh` builds
`apps/ios/Resources/Avatar/` (copied into the app as the folder `Avatar`):

- `Wav2ARKit.mlmodelc` (96 MB): `scripts/avatar/convert_wav2arkit.py`, the
  ONNX file pinned by revision and SHA-256 → fixed input `[1, 16000]` →
  ONNX Runtime (Python, for folding shape arithmetic only) → Reshape
  `allowzero` off → onnx2torch → TorchScript → Core ML (iOS 18, fp16
  compute) → int8 weights → `coremlcompiler`. Checked against the original
  on a Russian phrase from macOS `say`: mean |diff| 0.0015 (fp16 alone
  0.0012).
- `AvatarHead.usdz` (4.4 MB): `scripts/avatar/build_rocketbox.py`,
  [Microsoft Rocketbox](https://github.com/microsoft/Microsoft-Rocketbox)'s
  `Female_Adult_07` (MIT) at a pinned commit. Its `_facial.fbx` has ARKit's
  52 shapes (`AK_25_JawOpen`…, added in 2022) next to visemes and FACS;
  `scripts/avatar/fbx.py` reads the binary FBX (no FBX SDK, no Blender).
  Kept: everything above the chest (26 cm under the chin, cut at whole
  polygons) in the bind pose, 2.7k vertices; the skeleton goes, the 52
  shapes become UsdSkel blend shapes with ARKit names. Front and chin come
  from the shapes themselves (the eyelids that blink, the lowest point the
  jaw moves): a ponytail may stick out further than the nose. Three
  materials: head (2K colour, normal, roughness made from the specular map),
  clothes, hair cards (colour spread into the clear areas so no dark fringe,
  mask as its own grey texture: RealityKit reads opacity from a texture's
  first channel). `Rocketbox-LICENSE.md` ships next to it.
  `--ict` builds the earlier head instead: `scripts/avatar/build_head.py`,
  ICT-FaceKit (MIT) at a pinned commit, one 24k-vertex mesh with 57 blend
  shapes and flat colours (no textures: it reads as a clay bust).
- `Room.hdr` (1.6 MB) and `Backdrop.jpg` (48 KB): Poly Haven, CC0, pinned
  by SHA-256; `scripts/avatar/build_room.py` cuts the backdrop out of the
  tone-mapped panorama (a perspective view toward the window, blurred).

Without the folder the app still builds: the screen says there is no face.
Run `prepare-avatar.sh` (uv, ~640 MB download, ~10 min), then `xcodegen`.

**Measured (Simulator, iPhone 16, iOS 18.6, M1):** the head loads in
~1.6 s; the lip model in 8–9 s (every launch in the Simulator); a 1 s window
takes ~140 ms (the Simulator has no Neural Engine). On the M1 itself Core ML
takes 16–22 ms per window. Test the Face: the mouth opens and closes with
the syllables, teeth show, blinks and glances run. The app grows to 177 MB
(debug), ~106 MB of it the face.

**Simulator shortcut (debug builds):** launch arguments `-AICallFace` (opens
the screen) and `-AICallFaceTest` (also runs Test the Face after 3 s), e.g.
`xcrun simctl launch booted com.digital.type.swift.dev -AICallFaceTest`.

**Measured on the XR (build 15 over the cable, iOS 18.7):** first launch
after installing: the lip model loads in 24 s (Core ML compiles it for the
device) and the first windows average 1.3 s. From the next launch: load
1.9 s, **285 ms per 1 s window** (real time needs under 500 ms). The head
loads in about a second. The IPA grows from 28 MB to 123 MB.

**Not verified yet:**

- heat over a 30-minute call;
- lips against GPT-Live's real stream (timing of its bursts, barge-in,
  AirPods latency);
- the playback clock: `AVAudioPlayerNode`'s position is assumed to keep
  running while the queue is empty (either way the start is
  `max(position, end)`);
- whether Rocketbox's `…Left` shapes are the face's left as in ARKit
  (blinks and gaze are symmetric, so it only shows in one-sided shapes);
- the Rocketbox head on the XR (4.4 MB, 2.7k vertices: lighter than ICT's
  24k).

## After the first build: research and decisions

The head works but looks like a mannequin and only the lips move. Three
research reports (subagents, web sources, 2026-12-06):

- [IOS_AI_CALL_AVATAR_SCENE.md](IOS_AI_CALL_AVATAR_SCENE.md): a real 3D
  scene without JavaScript: engines (RealityKit, Filament, Unity as a
  Library, Godot, Unreal, SceneKit, Metal) and where to get a textured head
  with ARKit's 52 shapes.
- [IOS_AI_CALL_AVATAR_EXPRESSION.md](IOS_AI_CALL_AVATAR_EXPRESSION.md):
  emotions and expressiveness: models, a behaviour layer, emotion from the
  transcript, recording one's own face with TrueDepth.
- [IOS_AI_CALL_AVATAR_2D.md](IOS_AI_CALL_AVATAR_2D.md): a 2D face instead:
  portrait models, streaming-avatar services, Rive / Live2D, pre-generated
  clips.

Conclusions:

- **The XR stays on iOS 18** (iOS 26 dropped the A12), so RealityKit's
  2025–26 additions (soft shadows, `RealityView` post effects, splats) are
  out of reach. On iOS 18 RealityKit still has image-based lighting,
  shadow maps for directional and spot lights, PBR with clearcoat and sheen,
  Metal surface shaders, and post-processing through `ARView`'s render
  callback. Most of the mannequin look comes from flat colours, flat light,
  no shadow and an empty background, not from the engine.
- **Engines:** stay on RealityKit. If skin still looks like plastic after
  lighting and textures, the next step is Filament (Apache-2.0, native, a
  few MB, a subsurface skin model, post effects). Unity as a Library adds a
  second runtime and size; Personal is free under $200k a year in revenue
  and funding but only for games and entertainment, otherwise Pro at $2,310
  a year per seat (Unity's pricing pages, 2026; whether this app counts as
  entertainment is Unity's call). Unreal cannot be embedded in an existing
  app; SceneKit is soft-deprecated.
- **Expressiveness:** no open model gives ARKit's 52 with emotion and head
  pose on an A12; NVIDIA Audio2Face-3D does with an NVIDIA GPU server.
  Emotion goes on as layers over the lips: listening / thinking / speaking
  states, blinks at pauses, brows and nods on pitch accents, emotion from
  the transcript. ARTalk (pose, blinks, expression from audio; FLAME) is
  worth one benchmark on the phone before any server.
- **2D:** no portrait-from-audio model runs in real time on an A12;
  streaming services add 150–500 ms to each answer. A drawn character in
  Rive or Live2D runs at 60 fps on the XR and can take the same weights
  (the way Duolingo's Lily talks), but its quality is the artist's: a
  community sample looks plain, a commissioned rig costs real money, and it
  is a cartoon, not a person.

**The owner's choice (2026-12-06):** first, in RealityKit, lighting with a
shadow and a background; then a head with textures.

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
