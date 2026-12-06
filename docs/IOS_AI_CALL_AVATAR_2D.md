# 2D talking avatar instead of the 3D head: research report

> Research by a subagent (Claude Opus 5.5, medium effort) on 2026-12-06, from web sources only; nothing here was measured on the phone unless the note says so. Licence and price details were partly read through search snippets and secondary reports: check the primary text before paying or shipping. Decisions and the owner's choice: [IOS_AI_CALL_AVATAR.md](IOS_AI_CALL_AVATAR.md#after-the-first-build-research-and-decisions).

Date: 2026-12-06. Context: native Swift iOS app (iOS 18), target phone iPhone XR (A12, 3 GB RAM, 8-core ANE ~5 TOPS). A realtime voice call with GPT-Live (Russian, 24 kHz PCM out + streaming transcript). Right now the app shows a RealityKit 3D head driven by an on-device audio→ARKit-blendshapes model. No JS/WebView allowed.

Quick note on the sources: the field moves fast. Many figures below (prices especially) come from vendor pages or third-party aggregators that contradict each other. Where that happened I say so. Treat every price as something to re-check before committing to it.

---

## 0. TL;DR

- **Neural "photo comes alive" models can't run in real time on an iPhone XR.** The best on-device result found is a distilled Ditto ("talkinghead", Nov 2026, 169 MB). It reaches 25–27 fps on an **M3/M4 Pro** through Core ML, peaks at ~1.7 GB of memory, renders a finished clip rather than a stream, and was built/evaluated for Nepali and English [HF card]. An A12 has very roughly a tenth of that compute and 3 GB of RAM, so expect a few fps at best. bitHuman's on-device SDK requires an iPhone 16 Pro or newer. The lightest phone-side neural avatar found, Stork Live, does 60 fps on an iPhone 15 Pro Max with an 8.1 MB avatar + 3.3 MB lip model (vendor claim [stork.ai]); nothing is shown on an A12. Option (a) on the phone is therefore off the table for the XR. It would only work on a server or through a hosted API.
- **Server and hosted options exist and are cheap to try.** HeyGen LiveAvatar LITE mode takes your own audio at about $0.09–0.13/min. Simli takes PCM16 at 16 kHz at about $0.009–0.01/min (from the stork.ai comparison of pricing pages, 2 Dec 2026). Anam is $0.11–0.16/min past included minutes ($0.04 only at enterprise volume). Tavus costs about $0.26–0.35/min. Open models you can self-host include Kyutai AURA (Nov 2026, 20.7 fps at 576p on one H100, non-commercial), Ditto (Apache code, A100 + TensorRT) and MuseTalk (30 fps at 256² on a V100). The catch is latency: the video must be generated and then sent back. The audio either has to wait for the video (+150–500 ms on every reply) or play ahead of it, which breaks lip sync. That is a step back from the current zero-latency on-device setup.
- **A rigged 2D character (Rive or Live2D) is the 2D option that makes sense on an XR.** It runs at 60 fps at almost no cost, and you can drive it directly from the **existing** audio→ARKit-blendshapes model (jawOpen, mouthFunnel/Pucker, mouthSmile → mouth-open/form parameters). Duolingo's video-call character Lily is a Rive character driven by visemes, so this is a shipped, proven pattern. Rive's runtime is MIT with no runtime fees and has a native Swift runtime. Live2D's Native SDK is Objective-C++/Metal and is free for individuals and small businesses (under ¥10M/yr company revenue).
- **Pre-generated clips** work well for the *non-speaking* states: idle, listening, thinking, surprised. They can't produce correct speech on their own. For a photoreal character, any mouth overlay on top of the clips looks fake. For a flat, stylised character it can work, and at that point you are building a cheap 2D rig anyway.
- **Verdict:** 2D beats 3D here only if it is a **stylised illustrated character** (Rive/Live2D, or clips plus a sprite mouth). A "photo that talks" is not worth it on an XR. First step: a 1–2 day Rive spike that feeds the existing blendshape stream into a Rive state machine. Optionally add pre-generated idle/emotion clips as backgrounds later. Keep the 3D head as the fallback.

---

## 1. Real-time audio-driven portrait animation (variant a)

### 1.1 Open models

| Model | What it is | Speed (reported) | Runs on iPhone? | Licence | Notes for this use case |
|---|---|---|---|---|---|
| **LivePortrait** (Kuaishou, 2024) | Implicit-keypoint face reenactment (video/keypoints → portrait); not audio-driven by itself. JoyVASA and others add an audio→motion front end | ~12.8 ms/frame on an RTX 4090 (paper) | No public Core ML/iOS port found | Code MIT; uses InsightFace detector (non-commercial weights) | It is a renderer, so it needs a separate audio→motion model. A mobile port is conceivable on A17+/M-class chips, not on an A12 |
| **JoyVASA** (JD, 2024) | Audio → motion (diffusion) → LivePortrait renderer | Offline, not real-time | No | MIT code, LivePortrait/InsightFace deps | Shows the "audio→keypoints→renderer" split; also animates animal faces |
| **Ditto** (Ant Group, 2024–25) | Motion-space diffusion + LivePortrait-style renderer, built for streaming with low first-frame delay | Real-time on A100 with TensorRT (Ampere+) | Not the original | Apache-2.0 code; bundled InsightFace weights are non-commercial | The most practical open streaming model in 2025 |
| **"talkinghead"** (community distillation of Ditto, Nov 2026) | 169 MB distilled Ditto, one photo + speech → video | **~27 fps M4 Pro / 25 fps M3 Pro (Core ML, macOS 14+; decoder on GPU, not ANE)**, ~40 ms on an RTX 3050 Ti laptop, ~245 ms/frame in WebGPU | Only macOS shown; **~1.7 GB peak memory** during generation; an A12 is roughly 8–10x weaker, so **not real-time on an XR** (my estimate) | **Apache-2.0** (derived from Ditto Apache-2.0 + LivePortrait/S2G-MDDiffusion MIT) [HF card] | Photo + speech clip → MP4; streaming not stated. Built/evaluated for Nepali and English. Lip-sync slightly below Ditto (preliminary) |
| **MuseTalk 1.5** (Tencent Music, 2024–25) | Latent-space mouth inpainting on an existing video (dubbing), 256² face crop | 30 fps+ on a V100 | No | Code MIT (some mirrors say otherwise); weights card lists CreativeML OpenRAIL-M | Needs a *base video* of the character, which pairs well with pre-generated clips (section 3). Face region only, so the rest of the clip stays as generated |
| **Wav2Lip** (2020) and successors | Mouth-region GAN lip sync | Fast, low quality (blurry mouth at low res) | Wav2Lip-class models are small enough for mobile in principle | Wav2Lip: non-commercial | Successors: **FlashLips** (Dec 2025, >100 fps on H100, mask-free), **EfficientSync** (2026, 166 fps), **LiveSync** (Oct 2026, best sync scores, ~3x Wav2Lip latency). All GPU-server numbers |
| **LatentSync 1.5/1.6** (ByteDance) | Audio-conditioned latent diffusion lip sync | Offline. 1.6 needs 18 GB VRAM | No | Apache-2.0 | Quality reference for offline dubbing, not real-time |
| **SadTalker** (2023) | 3DMM coefficients from audio → face render | Offline, seconds per second of video | No | Apache-2.0 (with non-commercial parts) | Outdated; stiff |
| **EchoMimic v1/v2/v3** (Ant Group) | Diffusion; v3 is 1.3B "unified" human animation | Offline (v3 is faster than the large models but not real-time) | No | Apache-2.0 | Good quality, half-body in v2/v3 |
| **Hallo / Hallo2 / Hallo3** (Fudan) | Diffusion portrait animation; Hallo2 long-duration 4K; Hallo3 on a video DiT | Minutes per clip | No | MIT code; base model terms apply | Quality references, not interactive |
| **Sonic** (Tencent, 2025) | Audio-driven portrait focusing on "global audio perception" | Offline | No | Non-commercial (check) | Not interactive |
| **OmniHuman-1/1.5** (ByteDance) | Large DiT, full-body | Offline; available via ByteDance/CapCut/Dreamina products | No | Closed | Top quality, offline |
| **MegaPortraits / X-Portrait / X-Portrait 2** | Reenactment from a driving video (not audio) | X-Portrait offline; MegaPortraits real-time-ish distilled (Samsung) | No | Research / closed | Not audio-driven |
| **Teller** (CVPR 2025) | Autoregressive motion + renderer | Up to 25 fps (GPU) | No | Research | Early streaming design |
| **Real-time streamable talking portrait with deep-compression VAE** (CVPR 2026) | Block-wise AR denoiser + causal decoder | 42 fps at 512² on one GPU | No | Research | |
| **Kyutai AURA** (Nov 2026) | Causal few-step streaming avatar, distilled from 50-step teachers; no audio look-ahead | **1.3B: 20.7 fps at 576p on one H100**; 5B: 9.7 fps at 720p | No | Open weights; 1.3B reportedly CC BY-NC 4.0, 5B under Snap non-commercial terms | Newest and strongest open streaming model. Fine for personal non-commercial use; needs an H100-class GPU |
| **LiveFace** (Apr 2026 preprint) | Per-avatar compact neural decoder + shared compositor; ~20M INT8 params | 30 fps, ~19 ms/frame on a **Snapdragon 439** (low-end Android) | Design suggests an A12 would cope, but **no code/iOS port found** | Preprint | The direction that *could* bring photoreal 2D to an XR: train a small per-character decoder. Research, not a product |
| **MobilePortrait** (2024) | One-shot neural head, mobile | >100 fps on phones (review claim) | Research only | Research | Same remark |

**Russian:** all of these are acoustic (wav2vec/Whisper/HuBERT audio features → motion). Nothing is language-specific, and Russian generally works but is less precise than English/Chinese, which dominate the training data (HDTF, VoxCeleb, Chinese datasets). Common artefacts: under-articulated labials (м/п/б), mushy "ы/у". In my experience with this family, the result is acceptable at phone-screen size, not perfect.

**Identity drift:** one-shot renderers of the LivePortrait/Ditto kind keep identity well because every frame is warped from the same source image. Drift appears with large head turns, teeth/tongue ("hallucinated" teeth that change from frame to frame) and long sessions with diffusion-AR models. AURA's paper targets long-stream stability, but it is NC and server-only.

### 1.2 Hosted streaming-avatar APIs

All of these render on their GPUs and send video over WebRTC (mostly LiveKit or Daily). **None needs a WebView.** The LiveKit Swift SDK (or plain WebRTC iOS) can receive the video track natively. The key question is whether they accept **your own audio**, because the voice already comes from GPT-Live.

| Service | Bring your own audio? | Price (2026, re-check) | Latency (vendor claim) | Native iOS | Notes |
|---|---|---|---|---|---|
| **HeyGen LiveAvatar, LITE mode** | Yes. LITE = "video generation driven by your audio input; you handle STT/LLM/TTS" | 1 credit/min. ~$0.13/min on the $19 plan; ~$0.09–0.10/min on larger plans ($0.18 with their voice agent) [stork.ai, author's division of plan prices] | Sub-second | Plugins for LiveKit (Swift SDK), Pipecat/Daily, Agora; events over WebSocket. The LITE docs page names **no audio format and no native iOS SDK** [LiveAvatar docs] | LITE needs an agent sending audio: your own, or built-in connectors for ElevenLabs, Cartesia, **OpenAI Realtime**, Gemini Live; you pay your own STT/LLM/TTS. FULL mode = 2 credits/min. Photoreal |
| **Simli (Trinity)** | Yes. Raw PCM16, **16 kHz mono**, over WebSocket/WebRTC, min 250 ms chunks; `handleSilence` keeps the face alive between utterances | **~$0.009–0.01/min** (from $0.005 enterprise) [stork.ai, read from pricing page 2 Dec 2026]; an older aggregator said $0.05 | <300 ms speech-to-video (vendor) | JS/Python SDKs; a documented WebRTC signalling protocol makes a Swift client feasible; LiveKit/Pipecat plugins | Most direct fit: resample GPT-Live 24 kHz → 16 kHz and stream. Emotion presets (`faceId/emotionId`) |
| **Anam** | Yes (custom LLM/TTS modes; check "audio passthrough" in the docs) | Free 30 min/mo; **$0.11–0.16/min past included minutes**, $0.04 only at enterprise [stork.ai]; plans $299 / $999 per month | ~sub-second | Browser SDK (JS); LiveKit integration | Photoreal, expressive |
| **Tavus CVI (Phoenix)** | Primarily its own pipeline (Raven/Sparrow/Phoenix); custom LLM supported; own-audio is less direct | ~$0.31/min on Growth, $0.26–0.35 past included [stork.ai]; plans $22–975/mo, 30 s minimum per conversation | ~sub-second | JS/React; Daily-based | Most expensive; strongest "presence" features (perception, turn-taking) |
| **D-ID Agents / Streams** | Streams API accepts audio | No public per-minute rate; plan-based (~$14–35/mo for 32–90 streaming min) | ~1 s | REST + WebRTC | Older, weaker realism |
| **Hedra Live / Realtime Avatar** | Yes (was a LiveKit plugin, ~$0.05/min) | — | <100 ms claimed | — | **The LiveKit plugin is marked deprecated and the realtime avatar service "disabled".** Don't build on it |
| **bitHuman** | Yes | Creator $20/mo; ~$0.02/min self-hosted, $0.04 cloud [stork.ai] | Local on-device (4.0x real time on M5, vendor) | **Swift SDK, on-device, but requires iPhone 16 Pro+ / iPad M4+ / Mac M3+** | Shows on-device realtime avatars arrived in 2026, but not for an A12 |
| **Stork Live** [stork.ai, vendor's own blog] | Not stated | Flat plans (~$29/mo own avatar) | Local on-device | Open-source client incl. iOS | **60 fps on iPhone 15 Pro Max / Pixel 6 Pro**, 8.1 MB avatar + 3.3 MB lip model. Most phone-friendly neural avatar found; A12 untested |
| **Spatius** [stork.ai] | Not stated | $0.005/min past 80k min on $699/mo plan | Drawing on device, lip motion on their server | Web/iOS/Android SDKs | 25 fps on M5 Mac, 13.7 MB |
| **Protoface**, **MeshLite** [stork.ai] | Not stated | Protoface ~$0.01/min; MeshLite flat plan | Protoface server-rendered; MeshLite on-device (1.76M params, ~6 MB, not measured) | — | Minor players |
| **Kyutai AURA** (self-host) | Yes | Your GPU: H100 ~$2–3/h → ~$0.04/min per concurrent stream if fully used; idle cost otherwise | Causal, no look-ahead | Your own WebRTC | Non-commercial licence |

**The latency problem with any server-rendered face.** GPT-Live audio reaches the phone first. To get lips in sync you must (1) send the audio to the avatar service, (2) wait for frames, then (3) play the audio **delayed** to match the video, or let the service re-emit the audio with the video track. That adds roughly 150–500 ms to every turn of an already-delayed realtime conversation, plus jitter. Barge-in and interruption handling also gets harder because the avatar has buffered frames. There's also a second network leg and a second bill. On the XR, WebRTC decode at 512–720p is fine.

---

## 2. Rig-based 2D on device (cheap, real-time, XR-friendly)

### 2.1 Options

| | **Rive** | **Live2D Cubism** | **Spine** | **Sprite/viseme sheet** |
|---|---|---|---|---|
| iOS runtime | Native Swift package (`RiveRuntime`, iOS 14+), Metal-backed renderer; SwiftUI/UIKit views | Cubism SDK for Native: C++ core + Objective-C++ Metal sample (ARC disabled in the sample; Swift needs a bridging layer). Community Swift wrappers exist (Live2DMetal, ExARLive2D) | spine-ios (Swift, Metal) exists since 4.2 | Plain `CALayer`/SwiftUI image swaps |
| Driving from code | State machine **number/boolean/trigger inputs** (newer: data binding / view models). Blend states mix animations by a numeric input, so continuous jaw/form values work, not only discrete visemes | Set any parameter per frame: `ParamMouthOpenY` (0..1), `ParamMouthForm` (-1..1), `ParamEyeLOpen`, `ParamAngleX/Y/Z`, `ParamBodyAngleX`, `ParamBreath`… Built-in physics (hair, accessories) and eye-blink/breath helpers | Bones/slots/skins; set animation tracks and bone transforms | Pick a frame per viseme |
| Look | Flat/vector, Duolingo-style; raster images with mesh deformation are possible | Anime/illustration with parallax-y "2.5D" head turns: the VTuber look. Can be painterly | Game-character look | Simplest |
| Licence | Runtimes MIT, **no runtime fees/royalties**; editor subscription (~$9+/seat/mo, free tier for small use) | SDK free to develop with; release agreement required; **free for individuals/small businesses (<¥10M/yr company revenue)**, paid above that; "expandable applications" excluded | Paid editor licence (Essential/Professional) required to use runtimes | Free |
| Authoring cost | A rigged character with ~8–12 mouth shapes, blink, idle, emotions: 1–3 weeks for a Rive animator ($1–5k freelance) or DIY learning curve | A good Live2D rig: $500–3,000+ commissioned (VTuber market is large; many artists). Ready-made sample models exist | Similar to Rive | Hours |
| Real product | **Duolingo Video Call (Lily)**: Rive state machine with viseme mouth shapes, real-time from TTS | VTuber apps (VTube Studio, Animaze), many companion apps; a 2026 Show HN "FaceTime-style calls with an AI companion" uses Live2D | Games | Many cheap companion apps |

### 2.2 Driving the mouth from audio

You already run an **on-device audio→ARKit-blendshapes model**. That is the best possible driver for a 2D rig too. Its output is language-agnostic (acoustic), and it's already latency-aligned with playback.

Suggested mapping (smooth each value with a 30–60 ms one-pole filter):

| ARKit blendshape(s) | Live2D param | Rive input (numeric, blend state) |
|---|---|---|
| `jawOpen` (+ 0.5·`mouthLowerDown`) | `ParamMouthOpenY` = clamp(jawOpen·1.2) | `mouthOpen` 0..100 |
| `mouthSmileL/R` − `mouthFrownL/R` | `ParamMouthForm` (+ = smile) | `mouthSmile` |
| `mouthFunnel`, `mouthPucker` | `ParamMouthForm` toward −0.6..−1 (rounded "о/у") or a custom `ParamMouthPucker` if the rig has it | `mouthRound` |
| `mouthClose`, `mouthPressL/R` | force OpenY→0 (м/п/б closures) | `mouthClosed` trigger/weight |
| `eyeBlinkL/R` | `ParamEyeLOpen/ROpen` = 1 − blink | `blink` |
| `browInnerUp`, `browDownL/R` | `ParamBrowLY/RY` | `brow` |
| head pose (if the model outputs it) or procedural noise | `ParamAngleX/Y/Z` | `headTilt` |

For **Russian**, a two-parameter (open + form) Live2D mouth already looks convincing at phone size. The VTuber world uses exactly this. A richer rig adds an "о/у" rounded shape and a closed "м/п/б" shape. If you prefer discrete visemes (Rive viseme set like Duolingo), quantise the blendshape vector to ~8–10 classes: rest, closed (м/п/б), open (а), mid-open (э/е), spread (и/ы), round (о), narrow round (у), labiodental (ф/в), teeth (с/з/ш/ч), tongue (л/т/д/н). Then switch with a short crossfade.

Alternatives if you ever drop the blendshape model: amplitude/RMS → mouth open (cheapest, looks "puppet-like"); DSP formant-based vowel classification (Live2D's own `LipSync` uses RMS only); Rhubarb Lip Sync (offline, English-oriented, adds latency); timestamped visemes from a TTS (not available from GPT-Live, which only gives audio + transcript).

**Expressiveness for free:** the transcript stream, or a cheap classifier on it, can trigger emotion states (smile, thinking, surprised) in the state machine. Idle breathing, blinking, saccades and micro head motion are built into both tools. Together these are most of what makes a 2D character feel alive.

**Performance on an XR:** both Rive and Live2D are designed for low-end phones (Live2D games ran on 2015-era devices). Expect 60 fps at a few percent of GPU, versus a RealityKit PBR head. Battery and heat will be better than the 3D head.

---

## 3. Pre-generated clips (variant b)

### 3.1 Generating the clips

- **Character consistency:** generate one master portrait (image model). Feed it as the **start frame** and as a reference image into Kling (2.x/O1/3.0; reference "elements", start+end frames, newer versions accept in-between keyframes), Veo 3.1 (first/last-frame mode + reference images), Runway, Luma Ray2 (has a **loop toggle**), Seedance, Hailuo, etc.
- **Seamless loops:** set **first frame = last frame = the same "hub" pose image**. Every clip then starts and ends on an identical neutral frame, so any clip can follow any other with a hard cut or a short (100–200 ms) crossfade and no visible pop. Users report that same-first/last can still produce a little drift or a "breathing bounce" at the seam. A 4–8 frame crossfade or ping-pong (forward+reverse) hides it.
- **States to generate (5–8 s each, 2–3 variants per state to avoid visible repetition):** idle (2–3), listening (nods, attentive), thinking (eyes up/aside), smiling/laughing, surprised, sad/concerned, greeting/goodbye, "talking" (generic mouth movement, 3–4 variants).
- **Storage:** 512–720 px square HEVC at ~1–2 Mbit/s ≈ 1 MB per 5 s. 20–30 clips ≈ **20–40 MB**, fine to bundle or download. With alpha (HEVC with alpha), roughly 1.5x.
- **Cost:** a few dollars to a few tens of dollars of credits, plus curation time (expect to reject 50–80% of generations for drift, artefacts or teeth).

### 3.2 Playback on iOS

`AVQueuePlayer` + `AVPlayerLooper` per state, or two `AVPlayerLayer`s for A/B crossfades (animate opacity). Simplest is `AVSampleBufferDisplayLayer` or decoding to `CVPixelBuffer`s via `AVAssetReader` and drawing in Metal, which gives frame-exact switching at the hub frame. HEVC hardware decode on an A12 is fine. Switch only at loop boundaries, or crossfade mid-clip when speech starts.

### 3.3 The hard part: talking

| Approach | How it looks | Effort |
|---|---|---|
| **Generic "talking" loops that ignore the words**, gated by voice activity (play while GPT-Live audio is non-silent) | For a photoreal face, obviously wrong within seconds. Mouth shapes don't match and closures fall on vowels. For a stylised or small/distant character it's acceptable ("cartoon flapping"). Many cheap companion apps do this | Trivial |
| **Mouth-region overlay driven by visemes/blendshapes**: generate the clips with a closed or neutral mouth, track the mouth position per frame (store keypoints offline with Vision), composite a sprite mouth, or warp the lower face with the jaw value | Works for **flat/illustrated characters** (the mouth is a drawn shape). For photoreal it looks like a cut-out unless lighting and skin match perfectly, and head motion makes it swim. In practice this means building a mini rig | Medium |
| **On-device neural mouth inpainting** (Wav2Lip-class at 96–128 px on the ANE) | Wav2Lip-class quality is blurry; on an A12 maybe 10–20 fps for a 96 px crop (estimate, unverified); licence issues (Wav2Lip non-commercial) | High, risky |
| **Server real-time lip sync on top of the clip** (MuseTalk / FlashLips / LiveSync inpaints only the mouth of your pre-generated idle/talk clip) | Good. This is how MuseTalk-based "digital human" products work: a base video loop plus a real-time mouth. Same latency/A-V sync issues as section 1.2 | High (GPU server, streaming) |
| **Hosted avatar built from your clip** (HeyGen/Tavus/Anam/Simli custom avatars are trained from a short video of the character) | Good, photoreal | Low effort, per-minute cost, latency |

**What real products do:** Duolingo uses a **rig** (Rive + visemes), not clips. VTuber-style companion apps use **Live2D**. Character.AI's AvatarFX is an **offline** video model, not live. HeyGen/Tavus/Anam/Simli customers use **server-rendered streaming**. The cheap "AI girlfriend" apps generally use **clip banks plus generic talking loops**, and they look like it. xAI's Grok companions (Ani etc.) are rigged 3D characters, not 2D video. I didn't find a primary source on their pipeline.

---

## 4. Verdict

### When 2D beats 3D here

2D wins when the character is **illustrated/stylised** and rendered as a **rig** (Rive/Live2D). It is cheaper to make look good than a realistic 3D head, which falls into the uncanny valley quickly, especially with an imperfect audio→blendshape model. It is also lighter on the XR, easy to give a strong personality, and expressive with very few parameters. A drawn mouth with 2 parameters looks *intentionally* simple, whereas a 3D mouth with 52 blendshapes that is slightly off looks broken.

2D does **not** win when it means a **photoreal "photo that talks"** on an XR. Real-time neural animation doesn't run on an A12. Cloud rendering adds latency, cost, a network dependency and non-commercial licences for the good open models. Clip playback with generic talking looks fake on a realistic face.

For a personal voice assistant over one's notes, the face is ambience, not the product. Latency and reliability of the voice matter far more than photorealism. Anything that delays the audio to sync a cloud-rendered face is a net loss.

### Comparison

| Option | Dev effort | Asset cost | Running cost | Latency added | Quality on XR | Risk |
|---|---|---|---|---|---|---|
| **Keep 3D (RealityKit + blendshapes)** | 0 (exists) | 0 / model tweaks | 0 | 0 | Medium; uncanny if realistic; heavier GPU/battery | Low |
| **Rive or Live2D rig, driven by the existing blendshape model** | **~3–7 days** (view embed, mapping, state machine, emotion triggers) | DIY or $0.5–5k for a commissioned rig; sample models to prototype | 0 | 0 | **High for stylised; smooth 60 fps; low battery** | Low. Live2D needs ObjC++ bridging; Rive is native Swift |
| **Pre-generated clips + mouth overlay** | 1–2 weeks (clip generation/curation, hub-pose looping, mouth tracking, compositing) | $20–200 credits + curation time; 20–40 MB of assets | 0 | 0 | Rich idle/emotions; **speech looks fake unless stylised** | Medium (drift, seams, overlay mismatch) |
| **Streaming avatar API** (HeyGen LITE / Simli / Anam via LiveKit Swift or WebRTC) | 3–6 days (resample 24→16 kHz, send audio, receive track, A/V-sync and barge-in) | Avatar setup ~free | ~$0.01–0.16/min (Tavus ~$0.3) | **+150–500 ms per turn**, network-dependent | Photoreal, good lip sync, some drift | Medium-high (vendor churn: Hedra Live shut down; prices change; privacy of audio) |
| **Self-hosted real-time portrait model** (AURA / Ditto / MuseTalk on a GPU box) | 2–4 weeks (server, streaming, WebRTC, A/V sync) | 0 | GPU $1–3/h while in use (or idle-billed) | +200–600 ms | Photoreal; AURA best; Russian OK | High (ops, NC licences, GPU cost) |

### What to try first

1. **Rive spike (1–2 days).** Grab a free community Rive character with a mouth blend state (or a Duolingo-style sample), embed `RiveViewModel` in the call screen in place of the RealityKit view, and pipe the existing blendshapes (jawOpen, smile, funnel/pucker, close, blink) into numeric inputs at 60 Hz. Judge it on the XR with real Russian GPT-Live speech. If the mouth reads well, commission or author a proper character with ~10 mouth shapes plus states (idle, listening, thinking, happy, surprised) and drive the states from call phase plus transcript cues.
   - Choose **Live2D** instead if you want the anime/VTuber "2.5D" look with head turns and hair physics. Same driver mapping, more bridging work.
2. **Optional:** use generated **clips for idle/listening/thinking backgrounds** behind or around the rig, or for a "portrait mode" when the avatar isn't speaking. Don't try to make clips talk on device.
3. **Only if photoreal is a must:** prototype **Simli or HeyGen LiveAvatar LITE** via LiveKit's Swift SDK, measure the end-to-end added latency on cellular, then decide. Treat self-hosting AURA/Ditto as a hobby experiment (non-commercial licences, H100/A100-class GPU).
4. Keep the 3D head as a selectable option. The audio→blendshape model stays the single source of truth for every renderer.

---

## Sources

Real-time / open models
- Kyutai AURA blog (Nov 2026): https://kyutai.org/blog/2026-11-20-aura/
- AURA coverage (open weights, 20.7 fps, licences): https://aiweekly.co/alerts/kyutai-releases-aura-an-open-weights-streaming-avatar-model-that-runs-at-207 ; https://www.digitalapplied.com/blog/kyutai-aura-live-speech-avatar-single-gpu ; https://www.llmreference.com/model-family/aura-avatar
- Ditto (Ant Group): https://digital-avatar.github.io/ai/Ditto ; https://huggingface.co/digital-avatar/ditto-talkinghead ; https://arxiv.org/abs/2411.19509v3
- Ditto GGUF licence caveat (InsightFace non-commercial): https://huggingface.co/audio-cpp/DITTO-GGUF
- Stork Live comparison of real-time avatars (vendor blog, prices read 2 Dec 2026), source of the [stork.ai] figures: https://www.stork.ai/blog/real-time-talking-avatars-compared
- "talkinghead" distilled Ditto, Core ML on Apple silicon ([HF card] figures): https://comfyui-wiki.com/en/news/2026-11-26-talkinghead ; https://huggingface.co/suryatmodulus/talkinghead
- MuseTalk: https://github.com/TMElyralab/MuseTalk ; https://arxiv.org/html/2410.10122v3 ; https://huggingface.co/TMElyralab/MuseTalk/blob/main/README.md
- LatentSync: https://github.com/bytedance/LatentSync
- FlashLips: https://arxiv.org/html/2512.20033v1 ; EfficientSync: https://arxiv.org/pdf/2608.18832 ; LiveSync: https://arxiv.org/pdf/2610.23558 ; HighSync: https://arxiv.org/pdf/2605.16918
- EchoMimic v3: https://arxiv.org/html/2507.03905v3
- Teller (CVPR 2025): https://arxiv.org/html/2503.18429
- Streamable talking portrait with deep-compression VAEs (CVPR 2026): https://arxiv.org/html/2606.01620v1
- Decoupled self-forcing streaming talking heads: https://arxiv.org/pdf/2609.10317 ; DyStream: https://arxiv.org/pdf/2512.24408 ; InteractiveAvatar: https://arxiv.org/pdf/2606.22905
- LiveFace (mobile, Snapdragon 439): https://www.authorea.com/doi/full/10.22541/au.177585093.33533340/v1
- MobilePortrait: https://www.researchgate.net/publication/394625369_MobilePortrait_Real-Time_One-Shot_Neural_Head_Avatars_on_Mobile_Devices
- Talking-face paper tracker: https://github.com/liutaocode/talking-face-arxiv-daily

Hosted APIs
- HeyGen LiveAvatar LITE ([LiveAvatar docs]): https://docs.liveavatar.com/docs/lite-mode/overview ; credits: https://docs.liveavatar.com/docs/faq/credits ; https://help.heygen.com/en/articles/12758516-introducing-liveavatar ; https://anam.ai/blog/heygen-pricing
- Simli docs (PCM16 16 kHz, WebRTC signalling): https://docs.simli.com/api-reference/endpoint/LipsyncStream ; https://docs.simli.com/api-reference/webrtc-signaling-guide ; Pipecat Simli: https://docs.pipecat.ai/server/services/video/simli ; pricing (aggregators): https://o-mega.ai/agents/simli ; https://distillintelligence.com/news/simli
- Anam pricing: https://anam.ai/pricing ; FAQ: https://docs.anam.ai/resources/faq
- Tavus pricing: https://tavus.io/pricing ; https://www.activepieces.com/blog/tavus-pricing-plans-per-minute-rates-2026-guide ; https://usagepricing.com/blueprint/tavus
- D-ID pricing: https://creatify.ai/blog/d-id-pricing-(2026)-plans-credits-and-what-you-ll-actually-pay
- Hedra realtime avatar (deprecated LiveKit plugin): https://docs.livekit.io/agents/models/avatar/plugins/hedra ; https://pypi.org/project/livekit-plugins-hedra/1.5.0/
- bitHuman (on-device, iPhone 16 Pro+): https://www.stork.ai/blog/real-time-talking-avatars-compared ; https://sdtimes.com/ai/bithuman-launches-sdk-for-creating-ai-avatars/
- LiveKit pricing: https://livekit.com/pricing.md

2D rigs
- Rive Apple runtime: https://rive.app/docs/runtimes/apple ; state machines: https://rive.app/docs/runtimes/apple/state-machines.md ; pricing (MIT runtimes, no runtime fees): https://rive.app/pricing
- Duolingo Lily / Rive visemes: https://rive.app/blog/duolingo-s-ai-powered-video-call-brings-lily-to-life ; https://blog.duolingo.com/world-character-visemes ; https://blog.duolingo.com/ai-and-video-call
- Rive lip-sync patterns: https://rive.app/community/forums/support/fsnLLkXUaA62/lip-sync/ftyrdnSzhsd7 ; https://dev.to/uianimation/how-to-build-real-time-ai-lip-sync-using-rive-state-machine-viseme-data-26o7
- Live2D SDK licence: https://www.live2d.com/en/sdk/license/ ; https://help.live2d.com/en/sdk
- Live2D standard parameters: https://docs.live2d.com/en/cubism-editor-manual/standard-parameter-list/ ; lip sync: https://docs.live2d.com/en/cubism-sdk-manual/lipsync/
- Live2D Metal/iOS: https://community.live2d.com/discussion/1078/metal-for-live2d ; https://www.github.com/rlf23240/Live2DMetal ; https://github.com/Yang-Xijie/ExARLive2D
- Viseme → Live2D param table (Animaze): https://www.animaze.us/manual/gettingstarted2d/paramlist ; https://animaze.us/manual/technicalreference/live2davatars
- Show HN, Live2D AI companion calls: https://hn.svelte.dev/item/46759627

Clips / video models
- Start/end-frame and looping: https://artlist.io/blog/ai-video-start-and-end-frame/ ; https://community.adobe.com/bug-reports-403/generic-error-when-using-two-reference-frames-for-video-looping-in-veo-3-1-fast-1553443 ; https://www.elser.ai/blog/kling-3-vs-seedance-2-vs-veo-3-1-character-consistency ; https://wavespeed.ai/blog/ai-guides/keep-the-same-character-across-ai-video-shots/
- Companion app architecture (vendor view): https://blog.picassoia.com/more-ai-boyfriend-apps-adding-live-video-calls ; Character.AI AvatarFX: https://siliconangle.com/2025/04/23/character-ai-unveils-avatarfx-make-images-lifelike-chatbots/

Note: the Kyutai AURA blog page could not be fetched (navigation only), so AURA figures come from press coverage. Unverified/estimated items are marked as such in the text: A12 vs M-series compute ratios, per-minute GPU costs, authoring costs, and Wav2Lip-on-ANE fps.
