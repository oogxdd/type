# Making the call avatar expressive and emotional

> Research by a subagent (Claude Opus 5.5, medium effort) on 2026-12-06, from web sources only; nothing here was measured on the phone unless the note says so. Licence and price details were partly read through search snippets and secondary reports: check the primary text before paying or shipping. Decisions and the owner's choice: [IOS_AI_CALL_AVATAR.md](IOS_AI_CALL_AVATAR.md#after-the-first-build-research-and-decisions).

> **Correction (measured on the XR after this was written):** the 1.3 s per window and 24 s load were the first run only (on-device compilation for the Neural Engine). From the second launch: load 1.9 s, 285 ms per 1 s window, which is real time. Section 2's speed-ups are not needed for now.

Research date: 2026-12-06. Target: native Swift iOS 18 app, RealityKit head with ARKit 52 blend shapes, iPhone XR (A12, 3 GB, ANE, TrueDepth). Speech comes from a GPT realtime speech-to-speech model (Russian, 24 kHz PCM plus a streaming transcript, tool calls available).

Today the lips come from wav2arkit_cpu (wav2vec2-base + LAM Audio2Expression head, Core ML): about 1.3 s per 1 s window on the XR, 24 s load, small mouth motion on Russian, jawOpen below 0.13. On top of that run random blinks, small glances, head drift and a loudness nod.

---

## TL;DR

1. **People judge "alive" and "emotional" mostly from the eyes, brows, head and timing, not from lip accuracy.** The quickest big improvement is a *behaviour layer* on top of whatever lip signal exists:
   - an emotion state with expression presets (smile, concern, surprise, thinking);
   - prosody-driven brows and nods;
   - a conversational gaze model;
   - blinks timed to pauses;
   - a real *listening* mode while the user talks.
   All of it is procedural, costs close to zero CPU and runs fine on the A12.
2. **Emotion source:** the transcript already streams in. Classify each sentence (a cheap text LLM call or rules) into `{emotion, intensity}` and blend presets. Don't make the realtime model call a tool for every emotion change, because a function call interrupts or delays the spoken response. Spoken inline tags aren't an option either, because the voice model would read them aloud.
3. **Lips:** keep them cheap. Add a DSP fallback (RMS energy → jawOpen; spectral shape → funnel/pucker/stretch) and per-channel gain curves on the model output. Speed up Core ML (ANE placement, fp16, a fixed shape, a cached compiled model, and work-ahead, because realtime audio usually arrives faster than playback). The proper long-term fix is the EA approach: distil the big model into a tiny conv model of about 1 M parameters, a few MB and about 5 ms per chunk, trained on Russian audio.
4. **Record yourself:** the XR's ARKit face tracking at 60 fps can capture your own idle, listening, nod, smile, laugh and thinking clips plus emotion poses. Playing back real human micro-motion is what makes products feel alive, and NVIDIA ACE, Soul Machines and Tavus all use captured performance data.
5. **Server option:** NVIDIA Audio2Face-3D (open SDK under MIT, models under the NVIDIA Open Model License, commercial use allowed) is the strongest open audio → ARKit model with emotion. It outputs 11 emotion states, eyes, tongue and jaw. It needs an NVIDIA GPU with about 4–9 GB+ VRAM, which works out to roughly $0.4–1/h for an L4/A10-class cloud GPU. Do this only after the procedural layer is in place.

---

## 1. Audio-driven models with full-face or emotional output

| Model | Output | Emotion / upper face / head | Size and speed | Licence | On an A12 phone? |
|---|---|---|---|---|---|
| **LAM Audio2Expression** (Alibaba/aigc3d, OpenAvatarChat), the current model | 52 ARKit (adapted to FLAME topology by hand), 30 fps. Streaming weights and config released; a FLAME-expression version is not yet out | Mostly mouth. Weak brows and eyes, no head pose, no emotion control | wav2vec2-base encoder (~95 M) plus a small head. In OpenAvatarChat it runs on a server GPU | Apache-2.0 | Yes, but slow on the XR today (see §2) |
| **NeuroSync** (AnimaVR) | 61 ARKit-style channels (52 + head/eye extras) **+ 7 emotion channels** per frame, 60 fps, seq2seq transformer | Brows, eyes and head rotation included. The emotion outputs come from audio, so there is no explicit control | Transformer meant for a desktop GPU (exact parameter count not published) | **Conflicting:** the AnimaVR HF card says CC BY-NC 4.0, while the convaitech listing says MIT for revenue under $1M. Weights are gated | Not as-is. It might fit after Core ML conversion, but the licence has to be clarified first |
| **NVIDIA Audio2Face-3D v2.3** (regression, per actor: Mark/Claire/James) and **v3.0** (diffusion, multi-identity, ~180 M parameters, HuBERT encoder) | Skin (140-dim PCA, solved to ARKit blend shapes), **tongue, jaw, eyeballs**. ARKit weights through the blendshape solver | **Emotion input: neutral, amazement, anger, cheekiness, disgust, fear, grief, joy, out-of-breath, pain, sadness (0–1 sliders)**. Emotions are blendable one-hot vectors. Audio2Emotion (wav2vec2-large, ~315 M) can detect 6 of them automatically. Blinks, saccades and eye rotation are added as post-processing. Head pose is experimental and not in the core open-source release (ACE adds head and body through a separate animation graph) | v2.3 needs 0.52 s of audio per frame and is light. v3.0 streams with a 1 s window, 0.5 s stride and 2 diffusion steps. TensorRT on an RTX 4090: 453 fps per track (v2.3), 3269 fps (v3.0), so one cheap GPU serves many calls. Microservice: about 9 GB + 0.15 GB per stream VRAM. SDK: 4 GB+ GPU | SDK and training framework: MIT. Models: NVIDIA Open Model License per the HF cards, commercial use OK (the paper says only "open-weight and open-source"). The Audio2Emotion licence forbids using it for emotion recognition outside A2F | **Server only** (CUDA/TensorRT). No mobile build. Best server option |
| **EmoTalk** (ICCV 2023) | **52 ARKit blend shapes** | Emotion disentangled from content. Controls emotion category and level. Includes the 3D-ETF dataset | wav2vec2-large-class encoders, so heavy | **CC BY-NC 4.0** (a commercial licence is available on request) | Not realistic on an A12. Fine for personal or non-commercial experiments on a server |
| **EMOTE** (MPI, SIGGRAPH Asia 2023) | FLAME expression and jaw | Semantic emotion and intensity control, trained on MEAD | Heavy | Research-only (MPI licence) | No. FLAME would also need retargeting to ARKit |
| **UniTalker** (SenseTime, ECCV 2024) | Several heads at once (FLAME, mesh datasets, some blend shapes) | Lips first. Large multilingual training data | wav2vec2/WavLM-class | Research code | Not on device |
| **DiffPoseTalk** (SIGGRAPH 2024) | FLAME expression + **head pose** | Speaking style taken from a reference video | Diffusion, not real-time | Research | No |
| **ARTalk** (SIGGRAPH Asia 2025) | FLAME 50-dim expression + 6-dim pose: lips, expression, **head pose, blinks** | Style code from a short reference motion clip | Autoregressive over a multi-scale motion codebook, window-wise. **0.01 s per 1 s of motion on an A100, 0.057 s on an M2 Pro** | Mirrored README says MIT, the paper page names none (check the LICENSE file). FLAME itself has its own non-commercial licence | Not out of the question: the A12 is roughly 5–15× slower than an M2 Pro, which gives an estimated 0.3–0.9 s per 1 s if it converts to Core ML (untested). The best open option for head pose and blinks from audio. Needs a FLAME→ARKit retarget (e.g. a linear map fitted on paired data) |
| **FaceFormer / CodeTalker / SelfTalk / FaceDiffuser / ProbTalk3D** (successors) | Vertices or FLAME. A 2026 paper retrains FaceDiffuser and ProbTalk3D-X on **3DMEAD-ARKit** (MEAD converted to ARKit with MediaPipe) for emotion-controllable ARKit output | Emotion control in the retrained versions | Offline/GPU | Mixed research licences | No |
| **EA "Tiny is not small enough"** (TOG/SIGGRAPH 2025) | 78-dim in-house rig parameters (not ARKit) | Lips only, one neutral expression, no emotion or upper face | Teacher ~1 B parameters. **Students: ~0.23 M (3.4 MB) to ~3 M (21 MB), conv + FC only; S5 ~0.8 M takes 2.7 ms on a desktop CPU, 512 ms window, 64 ms future context** (figures read from a garbled table) | Paper is CC BY 4.0. No code or weights | **The method is exactly right for an A12** (see §2) |
| Disentangled speech- and expression-driven blendshapes (arXiv 2510.25234) | FLAME expression + jaw | Emotion is a linear additive layer (with a sparsity loss), the same idea as §3 done with learning | – | No code stated | No, but it supports the additive-layer design |
| Meta "Audio-driven real-time facial animation for social telepresence" (SIGGRAPH Asia 2025) | Latent code for Codec Avatars | Full face, under 15 ms of GPU time | – | Not released | No (proof that real-time full-face from audio works) |
| Listener models: **Active Listener** (2024, listener head pose from speaker audio), **Real-time nodding prediction** (ICMI 2025, VAP-based), **VividListener** (AAAI 2026) | Head pose and nods | Listening behaviour | Small (Active Listener is a graph model) | Research | Rules are enough (see §3). These papers give the timing statistics |

**Takeaways.** No open model in 2026 does all four of these at once: ARKit-52 output, controllable emotion, head pose, and running on a 2018 phone. The open emotional ARKit models are either non-commercial (EmoTalk, NeuroSync's AnimaVR card) or server-only (Audio2Face-3D). Head pose from audio is open only in the FLAME world (ARTalk, DiffPoseTalk). So on the phone, emotion has to be layered on procedurally or from recorded clips, and the lip model only needs to supply the mouth.

## 2. Making lips cheap and real-time on an A12

**Why the current model is slow.** 1.3 s per 1 s of audio for wav2vec2-base on an A12 almost certainly means much of the graph runs on CPU or GPU instead of the ANE. The A12 ANE is fp16 only. Some ops fall back: GroupNorm or LayerNorm in fp32, GELU variants, dynamic shapes, the positional conv with a large kernel and groups, and the attention reshape pattern. Things to check, roughly in this order:

1. **Op placement.** Use the Xcode Core ML Performance Report or `MLComputePlan` (iOS 17.4+) on the XR to see which ops land on the ANE. Set `computeUnits = .all` (or `.cpuAndNeuralEngine`). Convert with a **fixed input shape** (e.g. exactly 16000 samples) and `compute_precision=FLOAT16`, `minimum_deployment_target=iOS17/18`. If the CNN feature extractor or the positional conv falls off the ANE, **split the model** (feature encoder | transformer | head) so each part sits on its best unit.
2. **Load time (24 s).** Most of it is on-device ANE compilation. Compile once and keep the compiled `.mlmodelc` (and load it in the background at app start, not when the call starts). Later loads hit the ANE cache and are much faster. Weight compression (8-bit palettization, or 6-bit; iOS 18 supports grouped LUTs) cuts size and load time. **Int8 activation (W8A8) speedups need A17 Pro/M4**, so on the A12 compression mainly helps memory and load time, not compute.
3. **Trim the encoder.** Lip information sits mostly in the middle layers of wav2vec2. Using 6–8 of the 12 layers with the head fine-tuned (the head is small; train it on outputs from the full model) roughly halves compute. This needs a short training run.
4. **Work ahead instead of shrinking windows.** Realtime audio deltas usually arrive *faster than real time*. Measure the buffer depth in the app. If the app holds 1–2 s of unplayed audio, the 1 s window can be computed before it plays, and the 1.3 s cost only matters when the buffer runs dry. A deliberate **150–250 ms playback delay** at the start of each response (hard to notice in a voice call) adds headroom. Keep audio and visual offset under about 185 ms. Smaller windows (0.5 s) cut cost per call but lose context and quality. With wav2vec2, 1 s with 0.25–0.5 s overlap is typical.
5. **Fix the "small mouth" with calibration, not a new model.**
   - Apply per-channel gain/gamma curves (e.g. jawOpen × 3–4, clamped; mouthClose coupled).
   - Better: **drive jawOpen from RMS energy** (smoothed, 30–60 ms attack and 80–120 ms release), and keep the model's mouth-shape channels for rounding and spreading.
   - Better still: record yourself (see §4) reading Russian and fit a linear or tiny MLP map *model outputs → your ARKit weights*.
6. **DSP fallback, which also helps while the model warms up.**
   - uLipSync-style MFCC templates for the vowels А/Э/И/О/У plus silence; calibrate on recorded audio of the same voice.
   - Energy → jaw; spectral centroid and F1/F2 → funnel/pucker vs stretch.
   - Runs in about 0.1 ms per 10 ms frame with Accelerate/vDSP. Rhubarb and Oculus Lipsync are the classic examples; Oculus maps to 15 visemes.
   - This alone looks better than a model that barely moves the jaw.
7. **Transcript visemes.** Russian spelling is close to phonemic, so text → phonemes → visemes is easy. But the realtime API **gives no word or phoneme timestamps**, so alignment would need energy/syllable-nucleus matching. It's useful as a *prior* (e.g. О/У → pucker), not as the main driver. Not worth it before steps 5–6.
8. **The proper on-device solution: distil.** Follow EA's "Tiny is not small enough".
   - Run the big teacher (LAM-A2E, or Audio2Face-3D's ARKit output, or both) over hours of Russian speech, including the realtime model's own voice; record calls.
   - Train a conv-only student with about 1 M parameters, 64–128 ms latency and about 0.5 s context. The result is a few MB that runs in a few ms on the A12 (ANE, or even CPU with BNNS).
   - The teacher's emotional upper-face outputs (if the teacher is Audio2Face-3D or NeuroSync) carry over too.
   - Cost: a rented GPU for about 5–20 h (≈ $5–30).

## 3. Layered and procedural expressiveness (games, assistants)

This is how game dialogue systems (Unreal/MetaHuman, Convai, Inworld), ACE and research agents (BEAT, the USC NVBG, SmartBody) do it: **lip sync owns the mouth, and other layers own everything else**. Convai's Unity SDK composites its lip sync with a separate emotion controller. Inworld drives visemes from TTS timing and handles emotion separately.

### 3.1 Architecture (per frame, 60 Hz)
```
final = clamp(
    base_idle (recorded loop or noise)
  + emotion_preset(e, intensity)   * mask_upper + emotion_preset * mask_mouth_corners * k
  + lips (model/DSP)               * mask_mouth
  + prosody (brows, nods)
  + gaze (eyeLook*, small head follow)
  + blinks
  + listening gestures
)
```
- Use **critically damped springs** for every layer (time constant 120–400 ms). Ease emotions in over 300–600 ms and out over 1–2 s.
- Add 1/f noise (Perlin) to every non-zero preset so the face never freezes.
- Make expressions slightly **asymmetric** (L/R differing by 5–15%).
- Reduce smile while the jaw opens wide, and keep mouthSmile as a bias added to the lip shapes.

### 3.2 Emotion presets (ARKit 52), FACS-based starting values
| Emotion | Main weights |
|---|---|
| Warm/happy | mouthSmile_L/R 0.45, cheekSquint_L/R 0.35, eyeSquint_L/R 0.2, browInnerUp 0.05 |
| Laugh | above + jawOpen 0.25, mouthSmile 0.7, eyeSquint 0.45, head pitch bob 2–3 Hz |
| Interested/attentive | browOuterUp 0.2, browInnerUp 0.15, eyeWide 0.1, head tilt 4–6°, slight lean-in |
| Surprise | browInnerUp 0.7, browOuterUp 0.6, eyeWide 0.45, jawOpen 0.15 |
| Concern/sad/empathy | browInnerUp 0.55, browDown 0.1, mouthFrown 0.25, mouthPress 0.15, head pitch down 3° |
| Thinking | browDown_L 0.25 (one side), eyeLookUp/Out 0.4, mouthPress 0.2, mouthRollLower 0.1 |
| Doubt/skeptical | browOuterUp_R 0.35, browDown_L 0.2, mouthLeft 0.15, cheekSquint 0.1 |
| Annoyed (rare) | browDown 0.45, eyeSquint 0.25, noseSneer 0.15, mouthPress 0.2 |

Tune these by eye, or better, take them as the averages of your own recorded poses (§4).

### 3.3 Where the emotion state comes from
- **Text classifier on the streaming transcript (recommended).**
  - Split `output_audio_transcript.delta` into sentences.
  - Send each sentence (plus the last user utterance) to a cheap, fast text model with a strict JSON schema: `{emotion ∈ {neutral, warm, amused, laugh, interested, surprised, concerned, thinking, doubtful}, intensity 0–1, emphasis_words[], is_question}`.
  - That takes about 300–700 ms and costs fractions of a cent per call. The transcript usually runs at or slightly ahead of the audio, so the face changes around the start of the sentence.
  - Offline fallback: Russian keyword rules ("привет/рад" → warm, "ха-ха/смешно" → laugh, "к сожалению/жаль" → concerned, "?" → brow raise at the end, "!" → +intensity, "хм/ну" → thinking).
  - Apple `NLTagger` sentiment may or may not support Russian; check before relying on it.
- **Tool call by the realtime model** (`set_mood(emotion, intensity)`): fine for *rare, session-level* mood changes. In the Realtime API a function call is an output item that usually needs a `response.create` after the result, which can pause or split speech. Not suitable per sentence.
- **Instructions:** ask the realtime model to *speak* expressively (laughs, sighs, intonation). The prosody then carries emotion that the audio models and prosody rules pick up.
- **Audio emotion recognition** (Audio2Emotion, Hume prosody): Hume's prosody model gives 48 expression scores per utterance but is a paid cloud API. NVIDIA's Audio2Emotion is licensed only inside A2F. The text route is simpler and more reliable here.

### 3.4 Prosody → brows and head (speaker mode)
- **Pitch tracking:** YIN or autocorrelation on the 24 kHz stream (vDSP, about 0.2 ms per 20 ms frame). Keep a running speaker mean and SD of log-F0.
- **Pitch accent** (F0 z > 1.2 on a voiced segment with an energy rise): browInnerUp/browOuterUp pulse of 0.2–0.4 (rise 80 ms, decay 300 ms), plus a **head nod** (pitch 2–4°, 250–400 ms) on the stressed syllable. Literature: brow raises and nods mark emphasis (Ekman; Cassell et al. BEAT 2001). Head and brow motion correlate with prosody (Busso, Ding et al.).
- **Phrase end** (pause > 250 ms): small head settle or tilt, a blink with probability ~0.5, and gaze back to the user.
- **Questions** (from the transcript "?" or a rising terminal F0): brow raise and slight head tilt at the end.
- **Head motion amplitude:** scale with the RMS envelope. Typical speaking head motion is ±3–6° yaw and ±2–4° pitch, with 0.3–1 Hz components plus accents.

### 3.5 Gaze and saccades
- Use the "Eyes Alive" statistical saccade model (Lee, Badler & Badler 2002), which has separate talking and listening modes. SmartBody's defaults come from it.
- **Speaking:** look away at turn start and during planning, about 30–50% of the time away; return to the user at phrase ends.
- **Listening:** mostly mutual gaze, about 70–80%, with short glances away.
- Saccade size: mostly < 15°, duration ≈ 2.2 ms/deg + 21 ms. Hold gaze 0.5–3 s between saccades. Add tiny microsaccades and drift.
- **The head follows the eyes** for large shifts, at about 30–50% of the angle and 100–200 ms later.
- Blink on large gaze shifts (> 20°), with probability ~0.6.

### 3.6 Blinks
- Rates: about 17/min at rest, about 26/min in conversation, lower when concentrating.
- Speakers blink at phrase boundaries. Listeners blink at the end of the speaker's units, the feedback slots (Hömke et al. 2018).
- Shape: close in ~80–100 ms, hold ~30 ms, open in ~150–200 ms. About 10–15% are double blinks.
- Use a **gamma-distributed interval** (not uniform) and slight eyeSquint before the blink.

### 3.7 Listening behaviour (the user talks)
- Get the user's VAD from the mic, or the API's `input_audio_buffer.speech_started/stopped`.
- **Backchannel nods at the user's pauses or pitch falls**: 1–2 small nods of 3–6°, about every 3–8 s, not regular. The ICMI 2025 VAP-nod work shows timing at pauses is what matters.
- Attentive face: interested preset at 0.3, slight smile on positive words if ASR text is available. Mirror the user's laughter.
- Slow lean or tilt. Increase blinks near the user's phrase ends.
- **Thinking gap** (user stopped, response not started yet): gaze up or away, thinking preset 0.4, a small inhale (jawOpen 0.05, nostrils) about 200 ms before audio starts.
- **On greeting or call start:** warm smile at 0.6 with eye squint (a "Duchenne" smile; without cheekSquint and eyeSquint it reads as fake), plus a small nod.

### 3.8 Named references
- BEAT (Cassell et al., SIGGRAPH 2001).
- USC Nonverbal Behavior Generator (Lee & Marsella 2006).
- SmartBody saccade model.
- Eyes Alive (Lee et al. 2002).
- Blink studies: Bentivoglio 1997, Hömke et al. 2018, Brych et al. 2021.
- Speaker head nod and eyebrow prediction with LDCRF (Lee & Marsella, USC).
- Soul Machines' patent "Autonomous animation in embodied agents" (US 12,456,244 B2): assigns emphasis scores to words to drive animation.
- Audio2Face-3D's paper on smoothing the emotion track for streaming.

## 4. Recording your own expressions (TrueDepth + ARKit)

**What the XR gives you:** `ARFaceTrackingConfiguration` with 52 blend shapes plus head transform and gaze (`leftEyeTransform`/`lookAtPoint`) at 60 fps. Live Link Face records the same data as CSV (blend shapes plus head rotation), and Faceit, Unreal's LiveLinkFaceImporter and MotionBuilder scripts retarget it. An **in-app recorder** is simple: write `[timestamp, 52 floats, head quat, eye angles]` (and the mic audio) per frame to a file.

**What to record (≈ 15–30 min total):**
1. **Idle loops** (2–3 × 60 s): neutral and relaxed, just looking at the screen. This is the base layer of real micro-motion.
2. **Listening** (3–5 min): listen to someone talk (a podcast); natural nods, smiles, "мм", brow reactions.
3. **Gesture library** (one-shots): single and double nod, head shake, "hmm" thinking look-away, surprise, smile onset/offset, laugh, sigh, eye roll, skeptical brow, empathetic frown.
4. **Emotion poses** (5 s holds): for each preset in §3.2. Average them to get preset vectors.
5. **Talking in Russian with emotions** (5–10 min, with audio): neutral, happy, sad and surprised reading.
   - Calibrates the lip model (map wav2arkit outputs to your real weights).
   - Gives upper-face "talking" layers.
   - Is training data if you later fine-tune or distil a small audio → ARKit model.

**How to use it at runtime:**
- Loop the idle or listening clip as the base, crossfading 0.5–1 s at random cut points so it never visibly repeats.
- Add one-shot gestures triggered by events (pitch accent → nod clip; user pause → backchannel nod clip; emotion change → smile-onset clip).
- Mask channels so the lips still come from audio.
- Optional "motion matching": pick the talking-clip segment whose energy envelope matches the current speech and use its brows, eyes and head. This gives real human prosody–brow coupling without a model.
- **Retargeting:** if the avatar's blend shapes don't match your face's range, apply per-channel gain and offset (ARKit values are normalized, so gains are usually small).

**How products do it:**
- **Apple Memoji/Animoji:** pure ARKit tracking → blend shapes. Live performance, nothing generated.
- **NVIDIA ACE:** A2F-3D (actor-captured data: skin, tongue, jaw, eyes, 11 emotions) + Audio2Emotion + an animation graph that adds idle body/head and posture clips. The emotion sliders blend on top of audio-driven motion.
- **Inworld:** viseme blend weights from TTS phoneme timing; emotion state from the character engine drives separate animations.
- **Convai:** server-streamed ARKit/MetaHuman blend shapes in 10-frame chunks, composited with an emotion controller.
- **Soul Machines:** "Digital Brain" autonomous animation, a simulated affect and cognition model driving muscle-based faces built from scanned and annotated actors. Uses webcam perception for mirroring.
- **Tavus Phoenix-3/4, Raven:** neural video rendering of the full face. Phoenix-4 (Feb 2026) claims unified emotion states, active listening and backchannels.
- **Character.AI AvatarFX:** offline video generation from images, not real-time 3D.
- **Hume EVI:** measures prosody (48 expression scores) on the user's speech and conditions the reply and TTS prosody. Used for empathy, not for driving faces.
- The common pattern: **captured human data plus a behaviour or state model, with lips handled separately.**

## 5. Recommendation for this app (cheap → expensive)

Ordered by perceived improvement per effort.

**Step 1: behaviour layer (1–3 days, all on-device, ~0 compute). Biggest jump.**
- Rewrite the face compositor as layered springs with masks (§3.1).
- Conversation state machine: `idle → listening → thinking → speaking`, each with its own gaze, blink and head parameters (§3.5–3.7).
- Greeting smile and call-start nod. Duchenne smile presets.
- Prosody from the 24 kHz stream: RMS → jawOpen and head amplitude; YIN pitch → brow pulses and nods on accents; pauses → blinks and gaze-back.
- Blinks with a gamma distribution, timed to pauses.

**Step 2: emotion from the transcript (1 day).**
- Per-sentence classifier (a cheap text LLM with a JSON schema; Russian keyword rules as fallback) → emotion presets with intensity and decay.
- Optional realtime tool `set_mood` only for slow mood shifts.

**Step 3: make the lips visible (1–2 days).**
- Gain curves plus energy-driven jaw on the existing model output.
- A DSP vowel fallback (MFCC templates) for when the model lags or isn't loaded yet.
- Core ML fixes: ANE placement report, fixed shape, fp16, split model, background preload with a cached compiled model, 8-bit palettization, work-ahead buffering with a 150–250 ms playback delay. Target: under 0.5 s per 1 s window, or simply staying ahead of playback.

**Step 4: record yourself (1–2 days).**
- In-app ARKit recorder on the XR.
- Idle and listening loops, a gesture library, emotion pose averages, talking clips with audio.
- Replace procedural idle and listening with real clips; calibrate the lip mapping.

**Step 5: proper lips on device (1–2 weeks, about $10–30 of rented GPU).**
- Distil a ~1 M-parameter conv student (EA method) from LAM-A2E or Audio2Face-3D outputs on Russian speech plus your recordings.
- Run it in a few ms on the ANE, with ~100 ms latency and no 1 s windows.

**Step 6 (optional): server path for maximum quality.**
- Audio2Face-3D v3.0 (or v2.3 for cheap) on a cloud GPU, using the open SDK, not the NIM enterprise container.
- The phone streams the model's audio (resampled to 16 kHz) to the server, sending explicit emotion sliders from step 2. The server returns ARKit weights plus eye and tongue motion.
- Cost:
  - An L4/A10G-class GPU is ~$0.4–0.8/h on GPU marketplaces and ~$0.7–1.2/h at hyperscalers. Serverless per-second GPU billing makes personal use (a few hours of calls a month) cost a few dollars.
  - A always-on instance is $300–700/month.
  - NVIDIA's hosted A2F API on build.nvidia.com can be used for prototyping.
- A wild card for the phone: ARTalk runs at 0.057 s per 1 s on an M2 Pro, so a Core ML port *might* reach real time on the A12. That is worth one benchmark before paying for a server.
- ARTalk on the same GPU could add audio-driven head pose and blinks (FLAME → retarget), but steps 1 and 4 give most of that procedurally.

**What not to do:** don't spend time chasing a bigger end-to-end emotional model on the A12. None of the open ones fit, and the licences for the best emotional ARKit models (EmoTalk, NeuroSync) are non-commercial or unclear.

---

## Sources

- LAM Audio2Expression README: https://raw.githubusercontent.com/aigc3d/LAM_Audio2Expression/main/README.md
- OpenAvatarChat LAM system: https://deepwiki.com/HumanAIGC-Engineering/OpenAvatarChat/6.3-lam-system
- NeuroSync announcement: https://forums.unrealengine.com/t/introducing-neurosync-real-time-60fps-audio-to-face-animation-with-transformer-based-seq2seq-neural-networks/1987352
- NeuroSync HF (AnimaVR): https://huggingface.co/AnimaVR/NEUROSYNC_Audio_To_Face_Blendshape ; convaitech: https://huggingface.co/convaitech/NEUROSYNC ; Local API: https://github.com/marnec/NeuroSync_Local_API
- Audio2Face-3D paper: https://arxiv.org/abs/2508.16401 (HTML https://arxiv.org/html/2508.16401v1)
- A2F-3D v3.0 card: https://huggingface.co/nvidia/Audio2Face-3D-v3.0 ; v2.3 Mark: https://huggingface.co/nvidia/Audio2Face-3D-v2.3-Mark ; Audio2Emotion: https://huggingface.co/nvidia/Audio2Emotion-v3.0
- A2F-3D SDK README: https://raw.githubusercontent.com/NVIDIA/Audio2Face-3D-SDK/main/README.md ; Samples: https://github.com/NVIDIA/Audio2Face-3D-Samples
- A2F-3D microservice support matrix: https://docs.nvidia.com/ace/audio2face-3d-microservice/2.0/text/support-matrix.html ; config (emotions): https://docs.nvidia.com/ace/audio2face-3d-microservice/1.2/text/deployment/container-config.html
- NVIDIA ACE: https://developer.nvidia.com/ace ; hosted API: https://build.nvidia.com/nvidia/audio2face-3d
- EmoTalk: https://arxiv.org/abs/2303.11089 ; code/licence: https://raw.githubusercontent.com/psyai-net/EmoTalk_release/main/readme.md
- EMOTE: https://arxiv.org/abs/2306.08990 ; https://emote.is.tue.mpg.de/
- UniTalker: https://arxiv.org/abs/2408.00762
- DiffPoseTalk: https://huggingface.co/papers/2310.00434
- ARTalk: https://arxiv.org/abs/2502.20323 ; https://github.com/xg-chu/ARTalk ; https://xg-chu.site/project_artalk/
- Deploying speech-driven 3D facial animation in UE (3DMEAD-ARKit): https://arxivsignals.io/papers/2606.10753
- Towards Generative and Expressive 3D Facial Animations (ACM 2025): https://dl.acm.org/doi/10.1145/3756884.3768420
- Meta real-time telepresence: https://arxiv.org/abs/2510.01176
- Disentangled speech/expression blendshapes: https://arxiv.org/abs/2510.25234
- EA "Tiny is not small enough": https://arxiv.org/abs/2507.18352 ; https://electronicarts.github.io/tiny-voice2face
- DistilHuBERT: https://huggingface.co/ntu-spml/distilhubert
- Core ML optimization overview: https://apple.github.io/coremltools/docs-guides/source/opt-overview.html ; WWDC24 "Bring your models to Apple silicon": https://developer.apple.com/videos/play/wwdc2024/10159/
- uLipSync: https://github.com/hecomi/uLipSync ; Oculus Lipsync deep learning note: https://developers.meta.com/vr/blog/tech-note-enhancing-oculus-lipsync-with-deep-learning/
- Convai lipsync/blendshapes: https://docs.convai.com/api-docs/plugins-and-integrations/web-plugins/convai-web-sdk/lipsync-and-blendshape ; Unity: https://docs.convai.com/api-docs/plugins-and-integrations/convai-unity-sdk/getting-started/add-lip-sync
- Inworld lipsync (UE): https://docs.inworld.ai/unreal-engine/runtime/inworld-lipsync.md ; Unity: https://docs.inworld.ai/docs/tutorial-integrations/Unity/create-your-own/ovr-lipsync
- Hume prosody model: https://dev.hume.ai/docs/expression-measurement/models/prosody ; EVI FAQ: https://dev.hume.ai/docs/speech-to-speech-evi/faq
- Soul Machines autonomous animation: https://www.allthingsdistributed.com/2023/02/now-go-build-s03e05-soul-machines.html ; patent: https://patentsgazette.uspto.gov/week43/OG/html/1539-4/US12456244-20251028.html
- Tavus Phoenix-4: https://tavus.io/post/phoenix-4-real-time-human-rendering-with-emotional-intelligence ; Phoenix-3/Raven-0: https://siliconangle.com/2025/03/06/tavus-introduces-family-ai-models-power-real-time-human-face-face-interaction/
- Character.AI AvatarFX: https://www.techradar.com/computing/artificial-intelligence/character-ais-newest-feature-can-bring-a-picture-to-uncanny-life
- OpenAI gpt-realtime: https://openai.com/index/introducing-gpt-realtime/ ; no word timing event (community): https://community.openai.com/t/get-current-word-spoken-from-the-realtime-voice-api/1001915
- Eyes Alive: https://www.cis.upenn.edu/~badler/papers/EyesAlive.pdf ; SmartBody saccades: https://smartbody.ict.usc.edu/HTML/documentation/SB/Configuring-Eye-Saccades_20709915.html
- BEAT: https://www.media.mit.edu/gnl/publications/siggraph2001.pdf ; NVBG: https://ict.usc.edu/pubs/Nonverbal%20Behavior%20Generator%20for%20Embodied%20Conversational%20Agents.pdf ; speaker nods/brows: https://ict.usc.edu/pubs/Modeling%20Speaker%20Behavior-%20A%20Comparison%20of%20Two%20Approaches.pdf
- Blink rates: https://pubmed.ncbi.nlm.nih.gov/9399231/ ; speaking and blinking: https://pmc.ncbi.nlm.nih.gov/articles/PMC8500445/ ; listener blinks: https://pmc.ncbi.nlm.nih.gov/articles/PMC6291193/ ; https://dx.doi.org/10.1007/s10919-021-00387-x
- Listener head motion: https://arxiv.org/abs/2409.20188 ; real-time nodding (ICMI 2025): https://arxiv.org/abs/2507.23298 ; VividListener: https://ojs.aaai.org/index.php/AAAI/article/view/37567/41529
- Live Link Face CSV / retarget: https://faceit-doc.readthedocs.io/en/latest/mocap_importers/ ; https://github.com/alexdjulin/LiveLinkFace-CSV-Retarget-For-Motionbuilder

**Unverified or approximate:** GPU hourly prices (market ranges, not quotes); NeuroSync's licence (sources disagree); ARTalk's LICENSE file; whether `NLTagger` sentiment supports Russian; exact ANE op coverage on the A12 (measure on device). The expression weights in §3.2 are starting values to tune, not measured data.
