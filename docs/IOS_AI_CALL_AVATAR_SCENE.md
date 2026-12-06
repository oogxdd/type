# Native 3D talking-head scene on iPhone (no JS): engines, characters, recommendation

> Research by a subagent (Claude Opus 5.5, medium effort) on 2026-12-06, from web sources only; nothing here was measured on the phone unless the note says so. Licence and price details were partly read through search snippets and secondary reports: check the primary text before paying or shipping. Decisions and the owner's choice: [IOS_AI_CALL_AVATAR.md](IOS_AI_CALL_AVATAR.md#after-the-first-build-research-and-decisions).

Research date: 2026-12-06. Target device: iPhone XR (A12 Bionic, 4-core GPU, 3 GB RAM, TrueDepth, no LiDAR), **iOS 18**. Current app: RealityKit `ARView(cameraMode: .nonAR)`, ICT-FaceKit neutral head (~24k verts, ARKit-named blend shapes, flat UsdPreviewSurface colours), 3 directional lights, flat background, weights driven per frame through `BlendShapeWeightsComponent` from an on-device Core ML lip model.

Legend: [verified] = confirmed in a current source listed below; [est.] = my estimate / experience, not checked against a source in this session.

---

## 0. Hard constraint that shapes everything: the XR is stuck on iOS 18

iOS 26 dropped the iPhone XR/XS/XS Max (all A12). iOS 18 is the last major OS for this phone [verified: MacRumors, 9to5Mac]. Consequences:

- Every RealityKit feature added in 2025 (iOS 26) and 2026 (iOS 27) is **unavailable** on the owner's phone. That includes the new `PostProcessEffect` protocol for `RealityView` (iOS 26.0+) [verified: Apple docs], WWDC26 soft shadows for dynamic lights, the new Gaussian-splat support and cloth simulation in RealityKit (WWDC26 session 279) [verified], and any newer material features. Apple's PhysicallyBasedMaterial reference now lists a "Configuring subsurface scattering" group (`subsurfaceColor`, `subsurfaceWeight`, `subsurfaceRadius`…) and `LitLightingModel.isSubsurfaceScatteringEnabled`. I could not confirm which OS introduced them; they are not part of the iOS 18 RealityKit 4 feature set as I know it, so **assume they are not available on iOS 18** and check the availability badge in Xcode before relying on them.
- Build against the iOS 18 feature set, and if you want newer devices to look better, gate extras behind `if #available(iOS 26, *)`.

---

## 1. Rendering engines usable from Swift without JavaScript

### 1.1 RealityKit (current choice), iOS 18 feature set

What you get on iOS 18 [verified unless marked]:
- **PBR materials**: `PhysicallyBasedMaterial` (base colour, normal, roughness, metallic, AO, specular, clearcoat + clearcoat roughness/normal, sheen colour, emissive, opacity). Sheen exposes colour only [verified: dev forums]. Clearcoat is good for cornea/wet lips.
- **CustomMaterial** with Metal **surface shaders** and **geometry modifiers** (iOS 15+). You can write per-pixel albedo, normal, roughness, emissive, clearcoat, but you **cannot replace the lighting function** (lit / clearcoat / unlit models only) [verified: Apple docs]. So true SSS lighting is not possible; you can fake it (see section 3).
- **ShaderGraphMaterial** from Reality Composer Pro (MaterialX-based) works on iOS 18, but has rough edges: reports of `invalidTypeFound` with Occlusion Surface outputs and some nodes (e.g. Blurred Background) not working on iOS 18 [verified: dev forums 763404, 763413]. Fine for simple custom PBR graphs; test on device.
- **Image-based lighting**: `ARView.environment.lighting.resource = EnvironmentResource` (from an HDRI/EXR or a `.skybox` folder), plus per-entity `ImageBasedLightComponent` + `ImageBasedLightReceiverComponent` (iOS 18). `environment.background` can be `.color`, `.skybox(resource)` or a camera feed.
- **Lights and shadows**: Directional, Point, Spot light components; `DirectionalLightComponent.Shadow` and `SpotLightComponent.Shadow` for shadow maps on iOS; `GroundingShadowComponent` and `DynamicLightShadowComponent` (iOS 18) [verified: Apple docs; grounding shadows on iOS onto real-world surfaces are unreliable per a 2026 forum thread, irrelevant here since you render a virtual backdrop].
- **Blend shapes** on USD skinned meshes via `BlendShapeWeightsComponent` (RealityKit 4 / iOS 18) [verified: WWDC24 "Discover RealityKit APIs", Apple RealityKit page]. Skeletons (UsdSkel) and IK also exist, useful for eye/jaw joints.
- **Post-processing on iOS 18**: only via `ARView.renderCallbacks.postProcess` (iOS 15+), where you get the colour/depth textures and write the output yourself with Metal compute, MPS or Core Image [verified: Apple docs and sample "Using Metal Performance Shaders to create custom postprocess effects"]. That is enough for bloom, vignette, colour grading LUT, film grain, a cheap depth-based background blur. `RealityView` on iOS 18 has no post-process hook (that came in iOS 26), so **stay on ARView** if you want post FX on the XR.
- `RealityView` with `content.camera = .virtual` also exists on iOS 18 (non-AR), but brings no rendering advantage over ARView on iOS 18 and loses the post-process hook.

Missing / weak on iOS 18: no SSS, no screen-space reflections, no custom lighting model, no built-in DoF/bloom controls in non-AR mode (ARView renderOptions mostly disable AR camera effects), no hair/strand shading (anisotropic specular only by faking), limited transparency sorting (alpha-blended hair cards can sort incorrectly), limited control over frame rate and tonemapping (it uses its own filmic tonemapper; ShaderGraph/Unlit can opt out since iOS 18).

- Realism ceiling: **good "high-end mobile game" look** with textured head, IBL and one shadowed key light; skin will look slightly plasticky without a faked SSS term.
- Integration effort: lowest (you're already there). App size: 0 MB engine overhead. Licence: Apple SDK. A12: fine for one head; Apple's renderer is well tuned for its own GPUs.

### 1.2 SceneKit
Soft-deprecated at WWDC 2025: existing apps keep working, maintenance mode (major bug fixes only), no hard-deprecation date announced; Apple recommends RealityKit for new work [verified: WWDC25 session 288, dev forums 795520]. Technically it still runs on iOS 18 and has one real advantage: **shader modifiers at the `lightingModel` entry point**, which let you write your own per-light lighting (wrap/pre-integrated skin, Kajiya-Kay hair). Plus `SCNMorpher` for blend shapes, PBR, IBL, shadows, `SCNTechnique` for post. But investing new work in a deprecated framework is a bad bet; only consider it as a stop-gap if a custom skin lighting model is a must-have before an engine switch.

### 1.3 Raw Metal (own renderer)
Maximum control: pre-integrated skin, separable screen-space SSS (Jimenez), Kajiya-Kay hair, any post. You write: glTF/USD loading, skinning/morph (compute shader blend of 52 targets is trivial), shadow maps, IBL prefiltering, tonemapping, MSAA. Effort: weeks to months for a polished result; then you own it forever. App size ~0. Licence: yours. Performance on A12: best possible, if done well. Worth it only if the avatar becomes a core differentiator.

### 1.4 Google Filament (Apache-2.0)
Native C++ PBR engine with a Metal backend for iOS, clustered forward renderer, glTF loader (gltfio) with morph targets and skinning, IBL tooling (cmgen), and material models that include **subsurface** and **cloth** shading models plus clearcoat/anisotropy, plus built-in post (bloom, TAA/FXAA/MSAA, SSAO, DoF, colour grading, vignette) [verified: Filament README/materials doc for Metal, clustered forward, clear coat; subsurface/cloth models and post stack from Filament's material docs, est. for exact details]. Actively released (v1.71.x in mid-2026) [verified: release trackers].
- Integration: Obj-C++ bridge, render into a `CAMetalLayer` in a `UIViewRepresentable`; you build the scene graph yourself (no editor). Moderate effort (1–3 weeks to parity with what you have, then better lighting/post for free).
- App size: a few MB [est.]. A12: designed for mobile (Android mid-range first); fine.
- Realism ceiling: noticeably above RealityKit-iOS18 for skin (subsurface model, real post stack), still no hair strands.
- **Best "switch engine" candidate if you stay native and want more realism without Unity.**

### 1.5 bgfx (BSD-2)
Cross-platform low-level rendering abstraction (Metal backend). It's a renderer *API*, not an engine: no materials, no PBR, no glTF; you write everything as in raw Metal but portable. Not useful here unless you want Android/desktop parity of a custom renderer.

### 1.6 Unity as a Library (UaaL)
- Status: documented for iOS; host app embeds `UnityFramework`. In Unity 6.5+ the new *Swift Xcode project type* does **not** support UaaL yet ("will come in a future update"), so you use the classic Obj-C framework output and wrap it from SwiftUI [verified: Unity 6.6/6.7 manual, Unity discussions]. Only one Unity instance, full-screen-ish view management, unload/reload quirks; known pain points with memory on 3 GB devices [est.].
- Licence/cost: Runtime Fee cancelled (2024). Unity Personal is free up to $200k revenue+funding, splash screen optional since Unity 6, unlimited Personal seats from 2026; Pro $2,310/yr/seat (+5% from Jan 2026) [verified: unity.com pricing-updates]. Note Unity's terms say "Industry" (non-game) customers may not use Personal; an AI voice assistant app may arguably fall outside "gaming and entertainment"; check before shipping [verified wording on pricing page; applicability is a judgement call].
- App size: +30–60 MB minimum [est.]. A12: URP runs fine; HDRP not on mobile. Skin: Asset Store pre-integrated SSS skin shaders for URP exist; hair cards with proper shaders; Timeline etc.
- Realism ceiling: higher than RealityKit-iOS18 (custom lighting, SSS assets, post stack), mature character tooling (CC4, Daz, VRM/UniVRM, MetaHuman exporters all target Unity).
- Integration effort: medium-high (two runtimes, message passing for 52 weights per frame and audio sync; Core ML stays in the Swift host).

### 1.7 Unreal Engine (and MetaHuman in UE)
- No supported "Unreal as a library" for embedding into an existing native iOS app; forum threads are years of requests and hacks [verified: UE forums]. You'd have to make the whole app an Unreal app.
- UE 5.6/5.7 support iOS 15+; Epic doesn't publish an A12-specific floor in the pages I found [verified]. In practice a MetaHuman at mobile LOD on an A12 is borderline and app size is 100 MB+ [est.].
- Licence: free until $1M gross revenue per product, then 5% royalty for engine products [verified: UE EULA as summarised by CG Channel/Renderu].
- Verdict: wrong tool for a SwiftUI app with a talking head.

### 1.8 Godot (LibGodot / SwiftGodotKit), MIT
- Godot 4.6 (Jan 2026) shipped the initial **LibGodot** (embed the engine as a library); more embedding work (restart, UI embedding on iOS) was still in progress per GodotCon Amsterdam 2026 talk [verified]. **SwiftGodotKit** (Miguel de Icaza) pulls prebuilt libgodot iOS xcframeworks via SwiftPM (4.6.x-based) and lets you put a Godot view in a SwiftUI app and script in Swift [verified].
- Renderer on iOS: "Mobile" renderer (Vulkan via MoltenVK / Metal backend in newer versions). Screen-space SSS and some post effects are Forward+-only [est.: per Godot docs as I know them]. App size +30–40 MB [est.].
- Realism ceiling: similar to or slightly above RealityKit-iOS18 on mobile; you can write a custom `light()` shader function (so pre-integrated skin / wrap lighting is easy), which RealityKit doesn't allow.
- Effort: medium; community-driven embedding path, expect rough edges. Attractive if you want an open-source engine with an editor and custom lighting.

### 1.9 Others
- **Gaussian-splat heads** (AGORA Dec 2025: 60 FPS on phones; LAM 2025: one-shot animatable heads from one photo driven by FLAME; 3D Gaussian Blendshapes) [verified: arXiv]. Photoreal, but research-grade, FLAME-driven (needs ARKit→FLAME expression mapping), and RealityKit's native splat support is iOS 27+ only. A custom Metal splat renderer (e.g. the open-source MetalSplatter project) is possible on iOS 18 but A12 performance with tens of thousands of animated splats plus Core ML is unproven. Watch, don't build yet.
- **Rive / Lottie / 2.5D**: if a stylised 2D talking head would do, it's far cheaper; out of scope here.

### 1.10 Comparison table

| Engine | Realism ceiling (head) | Integration effort into existing SwiftUI app | Added app size | A12 + Core ML headroom | Licence / cost | Notes |
|---|---|---|---|---|---|---|
| RealityKit (iOS 18) | Good PBR; no SSS/custom lighting | None (current) | 0 | Good | Apple SDK | Post FX only via ARView `postProcess` |
| SceneKit | Good; custom lighting via shader modifiers | Low-medium | 0 | Good | Apple SDK | Soft-deprecated 2025, don't invest |
| Raw Metal | Highest (you write SSS, hair) | Very high | ~0 | Best if done well | Own | Months of work |
| Filament | High (subsurface/cloth models, full post) | Medium (C++ bridge) | few MB [est.] | Good | Apache-2.0 | Best native upgrade path |
| bgfx | Whatever you write | Very high | ~1–2 MB [est.] | Good | BSD-2 | Just a render API |
| Unity (UaaL) | High (URP + SSS skin assets) | Medium-high, two runtimes | +30–60 MB [est.] | OK, watch memory on 3 GB | Free < $200k; Pro $2,310/yr | UaaL not in Swift project type yet |
| Unreal | Highest on paper | Not embeddable; whole app in UE | 100 MB+ [est.] | Borderline | Free < $1M, then 5% | Not a fit |
| Godot (LibGodot) | Medium-high (custom `light()`) | Medium, experimental | +30–40 MB [est.] | OK | MIT | SwiftGodotKit, 4.6 |
| Gaussian splats | Photoreal (identity-specific) | High, research code | small–medium | Unproven on A12 | Varies (many non-commercial) | RealityKit splats need iOS 27 |

---

## 2. Characters with ARKit 52 blend shapes and real textures

| Source | Look | ARKit 52? | Textures / eyes / hair | Licence & cost | Path to RealityKit |
|---|---|---|---|---|---|
| **Character Creator 4 (Reallusion)** + Headshot (photo → head) | Realistic, game-ready | Yes, via ARKit-compatible facial profile / script that builds 52 ARKit-named shapes (naming needs care; eye look is bone-driven in CC4) [verified: NVIDIA ACE doc, Reallusion feedback tracker] | Full PBR skin, eyes with cornea/occlusion meshes, hair cards, brows, lashes | CC4 + Headshot paid (several hundred USD) [est.]. Standard Licence now includes export to third-party engines; but some CC components (and mass-distributed apps) may need Extended licences; Reallusion's pages conflict, check [verified wording] | FBX → Blender → USDZ (bake materials to PBR) |
| **MetaHuman** (Epic) | Best-in-class realistic | Face is rig/DNA-driven; ARKit shapes are a pose-asset mapping, not stored morphs. Export via third-party Fab plugin that writes glTF with ARKit 52 shapes derived from Epic's ControlRig mappings; plain FBX export from UE 5.7 gives a static face [verified: Fab listing, UE forums] | 4K skin, great eyes, strand grooms (need cards for mobile) | Since MetaHuman 5.6 (June 2025): usable in **any engine/DCC, commercially**, under UE EULA; free below $1M/yr revenue; MetaHumans are "non-engine products" so no 5% royalty in other engines; can't be used to train AI models [verified: CG Channel, Digital Production, metahuman.com]. Some third-party trackers note older content-licence clauses still conflict; read the current EULA | UE → glTF exporter (paid plugin) → Blender (decimate to LOD1–2, ~10–20k verts face) → USDZ |
| **FaceNinja** (photo → MetaHuman-topology head) | Realistic, from a photo | Yes, 52 ARKit | 4K skin; GLB/FBX/MetaHuman zip | $9.99/head [verified: vendor page] | GLB → Blender → USDZ |
| **KeenFace** | Realistic, from photos | "51" ARKit (check) | 4K PBR, MetaHuman topology | Vendor pricing | Same |
| **Hyper3D ChatAvatar** | Realistic, from text/photo | ARKit-compatible expressions | PBR package | Paid | Same |
| **Avaturn** | Realistic-ish, from selfies | Yes, 52 ARKit + visemes | GLB/FBX/VRM, body included | Free tier for app integration; API/PRO plans reportedly ~$800/mo [verified only via aggregators] | GLB → USDZ |
| **Ready Player Me** | Stylised | (had ARKit) | — | **Shut down 31 Jan 2026** after Netflix acquisition [verified: TechCrunch, Road to VR] | Not an option |
| **VRoid Studio / VRM** | Anime/stylised | Via "Perfect Sync": add 52 ARKit shapes with HANA_Tool (v5 for VRM 1.x, ¥1,500) or FaceKeys Blender add-on [verified] | Toon textures, hair meshes (no alpha-card problem) | VRoid free; model licence per VRM metadata | VRM (glTF) → Blender → USDZ; toon look via Unlit/Custom material |
| **Daz 3D Genesis 9** + Face Mojo | Realistic | G9 face rig is ARKit-based; Face Mojo ($99.99) for ARKit retargeting [verified] | Full PBR | Daz content needs an **Interactive Licence** per asset for use in apps [est.: Daz policy as I know it; not re-checked] | FBX → Blender → USDZ |
| **Mixamo** | Body rigs/animations only | No facial blend shapes | — | Free | Only useful later for upper-body idle animations |
| **Paid marketplace heads** (RenderHub, CGTrader, Superhive, Fab, Sketchfab) with "52 ARKit" | Varies | Yes (listed) | Usually PBR | Per-asset royalty-free licences, ~$30–150 [est.] | FBX/GLB → USDZ |
| **Free/CC0 heads** | — | I found **no CC0 head with 52 ARKit shapes + textures**. Free "MetaHuman head 52 blendshapes" on Gumroad is study-only, no textures; Eisko free scan head is CC BY-NC [verified] | | | |
| **Photogrammetry of own face** | Photoreal identity | No; you must transfer shapes (wrap onto ICT-FaceKit / FLAME topology with Wrap3/R3DS or Blender, then transfer the 52 shapes) | Albedo from capture (needs delighting) | Own | TrueDepth on XR gives rough depth; better: ~50 photos + RealityScan/Metashape, or a FaceNinja/KeenFace photo service |
| **Open source**: face-to-blendshape-3d (MediaPipe landmarks → 52 ARKit morphs) | Low-detail mask | Yes (approximate) | Photo texture | MIT-ish (check repo) | Prototype only |

Key insight: you already have the best part, an **ARKit-named blend-shape rig on ICT-FaceKit topology**. ICT-FaceKit is a morphable model; you can also fit its identity to a scan or photo and keep all 57 expression shapes. Any new head must either come with ARKit-named shapes or be wrapped onto ICT topology so shapes transfer.

Eye look: ARKit `eyeLook*` weights are blend shapes on ARKit's own mesh, but most realistic heads (CC4, MetaHuman) rotate eyeballs with joints. In RealityKit, drive eyeball entity rotations from `eyeLookIn/Out/Up/Down` (or from a simple gaze/saccade generator, since the lip model probably outputs no eye data) rather than relying on eyelid blend shapes alone.

---

## 3. Recommendation for this app

### Phase 1 (stay in RealityKit on ARView, ~1–2 weeks): make it stop looking like a mannequin
Most of the "mannequin" look comes from flat colours, no IBL, no eyes, no hair and an empty background, not from the engine.

1. **Lighting**
   - Image-based light from a soft studio HDRI (Poly Haven, CC0, e.g. a studio softbox or a warm interior; 1K–2K EXR is enough). Set `arView.environment.lighting.resource` and tune `intensityExponent`. This replaces most fill lights and gives specular reflections on skin/eyes.
   - One **key**: `DirectionalLightComponent` (or `SpotLightComponent` for softer falloff) 30–45° to the side and above, with `.Shadow` enabled (shadow map: nose/eye-socket/neck shadows are the single biggest realism win). Keep **only one** shadow-casting light on A12.
   - **Rim**: a spot light from behind/above, no shadow, slightly cool tint, separates the head from the background.
   - Fill comes from IBL; drop one of the current three directional lights.
2. **Backdrop**
   - Cheapest good look: a large curved "cyclorama" plane or a portrait-style **pre-blurred photo** of a room on a plane/skybox (`environment.background = .skybox(...)` or an unlit textured quad far behind). Pre-blurring the image in the asset fakes depth of field for free.
   - Optional post via `renderCallbacks.postProcess`: vignette + mild colour-grade LUT + subtle bloom with MPS (~1 ms on A12 at native res [est.]). Skip real DoF.
3. **Head**
   - Fastest realistic path: buy/commission a textured head that already has 52 ARKit shapes (FaceNinja $9.99 from a photo, CC4 + Headshot, or a marketplace "52 ARKit" head), or a MetaHuman via the glTF ARKit exporter (free under $1M revenue; no AI training). Decimate to ~10–20k verts for the face mesh, 2K textures (albedo, normal, roughness, AO/cavity), ASTC-compressed in the USDZ.
   - Alternative that keeps your rig: texture ICT-FaceKit itself (project a photo/scan texture onto its UVs), keeping the shapes you've already validated.
   - **Fake SSS** in a `CustomMaterial` surface shader: warm (reddish) albedo in thin/cavity areas, slightly lower normal-map strength for diffuse, and a small emissive term = red-shifted wrap lighting computed from the key-light direction passed in as a custom parameter (`custom.value` uniform). Plus roughness map (oilier T-zone) and specular ~0.35–0.5. This gets most of the "skin, not plastic" look.
4. **Eyes**: separate eyeball spheres with iris/sclera texture; a cornea shell or clearcoat (`clearcoat = 1`, low clearcoat roughness) for the catchlight; an "eye occlusion" mesh (alpha-darkened shell at the lid line) to kill the "doll eye" look. Drive eyeball rotation (gaze + small saccades + blinks via `eyeBlink*`). Animated eyes and blinks matter more than skin detail.
5. **Hair/brows/lashes**: on A12 avoid many layers of alpha-blended hair cards (overdraw + RealityKit transparency sorting issues). Options in order of cost: (a) a solid sculpted hair mesh with an anisotropic-looking texture (stylised but clean), (b) a hair cap + 1–2 layers of alpha-*tested* cards, (c) short hair or a hat. Brows and lashes: alpha-tested cards or painted into the albedo. Bald with good lighting already looks better than the current state.
6. **Idle life**: subtle head bob/rotation from speech energy, breathing, blink every 3–6 s. Cheap and huge for perceived quality.

### Frame budget on A12 with Core ML running
- 60 fps = 16.7 ms GPU+CPU per frame; aim for **≤ 8–10 ms GPU** for the scene so the lip model, audio and UI have headroom and the phone doesn't throttle during long calls. Consider 30 fps if thermals become a problem: lip-sync at 30 fps is visually fine [est.].
- Make sure the lip model runs on the **Neural Engine** (`MLModelConfiguration.computeUnits = .cpuAndNeuralEngine`), so it doesn't compete with RealityKit for the GPU. Profile with Instruments (Core ML + Metal System Trace) to confirm no GPU fallback.
- Budget for the scene: ≤ ~50k triangles total, 1 shadow-casting light (1024–2048 shadow map), 4–6 textures at 2K ASTC, MSAA 4x (ARView default), no real-time reflections. 52 blend shapes on a ~20k-vert mesh is cheap (done on GPU).
- Memory: 3 GB phone; keep textures ≤ ~60–80 MB resident [est.]. Unity/Godot runtimes add 100+ MB resident on top [est.], one more reason to stay native.

### When to switch engines
Switch only if, after Phase 1, the owner still wants something RealityKit-on-iOS-18 cannot do:
- **Real skin SSS, a real post stack, custom lighting** but staying native/small → **Filament** (Apache-2.0, few MB, subsurface model, bloom/DoF/TAA, glTF with morphs). Best upgrade path.
- **Upper body, cloth, lots of off-the-shelf character content and shaders**, accepting +30–60 MB and two runtimes → **Unity as a Library** (check the "Industry" restriction on Personal).
- **Open-source engine with editor and custom `light()` shaders** → **Godot 4.6 via SwiftGodotKit**, experimental embedding.
- Not recommended: Unreal (not embeddable), SceneKit (deprecated), raw Metal/bgfx (only if the avatar becomes the product's core and you're ready to own a renderer).
- If the user base moves to newer phones (iOS 26/27), RealityKit itself gets post-process effects for `RealityView`, better shadows and Gaussian splats, which may remove the need to switch at all.

---

## Sources

Platform / RealityKit / SceneKit
- iOS 26 drops A12 iPhones: https://www.macrumors.com/2025/06/09/ios-26-supports-iphone-11-and-newer/ ; https://9to5mac.com/2025/06/09/ios-26-supports-these-recent-iphones-but-drops-three-models/
- WWDC25 "Bring your SceneKit projects to RealityKit" (SceneKit soft-deprecated): https://developer.apple.com/videos/play/wwdc2025/288/ ; https://developer.apple.com/forums/thread/795520 ; https://developer.apple.com/documentation/realitykit/bringing-your-scenekit-projects-to-realitykit
- WWDC24 blend shapes in RealityKit: https://developer.apple.com/videos/play/wwdc2024/10106/
- RealityKit overview (RealityKit 4, blend shapes, IK): https://developer.apple.com/augmented-reality/realitykit
- RealityKit updates: https://developer.apple.com/documentation/updates/realitykit
- Lights and shadows: https://developer.apple.com/documentation/realitykit/directionallightcomponent ; https://developer.apple.com/documentation/realitykit/directionallightcomponent/shadow ; https://developer.apple.com/documentation/realitykit/dynamiclightshadowcomponent ; https://developer.apple.com/documentation/realitykit/groundingshadowcomponent ; https://developer.apple.com/forums/thread/840525
- Materials: https://developer.apple.com/documentation/realitykit/physicallybasedmaterial ; https://developer.apple.com/documentation/realitykit/custommaterial ; https://developer.apple.com/documentation/realitykit/custommaterial/surfaceshader ; https://developer.apple.com/documentation/realitykit/litlightingmodel ; https://developer.apple.com/forums/thread/683324
- ShaderGraph issues on iOS 18: https://developer.apple.com/forums/thread/763404 ; https://developer.apple.com/forums/thread/763413
- Post-processing: https://developer.apple.com/documentation/realitykit/arview/postprocesscontext ; https://developer.apple.com/documentation/realitykit/using-metal-performance-shaders-to-create-custom-postprocess-effects ; https://developer.apple.com/documentation/realitykit/postprocesseffect (iOS 26+)
- RealityView virtual camera: https://developer.apple.com/documentation/realitykit/realityview ; https://developer.apple.com/forums/thread/763808
- WWDC26 RealityKit advances (lighting/shadows, splats, cloth; iOS 27): https://developer.apple.com/videos/play/wwdc2026/279/

Other engines
- Filament: https://github.com/google/filament ; https://google.github.io/filament/
- Unity as a Library iOS: https://docs.unity3d.com/Manual/UnityasaLibrary-iOS.html ; Swift project type note: https://discussions.unity.com/t/apple-swift-xcode-project-type-for-ios-ipados-and-tvos-available-in-unity-6-5/1713471 ; SwiftUI guide: https://medium.com/@mominaman/unity-as-a-library-swiftui-ios-786c4f58f1d7
- Unity pricing: https://unity.com/products/pricing-updates ; https://unity.com/pricing
- Unreal iOS requirements: https://dev.epicgames.com/documentation/unreal-engine/ios-ipados-and-tvos-development-requirements-for-unreal-engine ; embedding requests: https://forums.unrealengine.com/t/importing-unreal-engine-as-a-library-into-ios-app-project/2296255
- Godot / LibGodot: https://godotengine.org/releases/4.6/ ; https://phoronix.com/news/godot-4.6-released ; https://talks.godotengine.org/godotcon-ams-2026/talk/DQXZZC/ ; https://github.com/migeran/libgodot ; https://github.com/migueldeicaza/SwiftGodotKit ; https://christianselig.com/2025/05/godot-ios-interop/
- Gaussian head avatars: https://arxiv.org/html/2512.06438v3 (AGORA) ; https://arxiv.org/html/2502.17796v2 (LAM) ; https://arxiv.org/html/2404.19398v2
- Skin rendering background: https://therealmjp.github.io/posts/sss-intro ; https://developer.nvidia.com/gpugems/GPUGems3/gpugems3_ch14.html ; https://www.activision.com/cdn/research/Separable_Subsurface_Scattering_Expanded_Technical_Report_NEW.pdf

Characters
- MetaHuman licence change (2025): https://www.metahuman.com/en-US/license ; https://www.metahuman.com/news/metahuman-leaves-early-access-with-a-feature-packed-new-release ; https://www.cgchannel.com/2025/06/you-can-now-sell-metahumans-or-use-them-in-unity-or-godot/ ; https://digitalproduction.com/2025/06/05/metahumans-graduate-ready-for-unity-godot-and-the-fab-cash-register/ ; https://wiki.licenseware.io/wiki/twinmotion-realityscan-and-metahuman-licensing/
- MetaHuman → glTF with ARKit shapes (Fab): https://www.fab.com/listings/88fa82af-3210-42e1-81f0-9a613da436ef ; ARKit pose-asset mapping: https://forums.unrealengine.com/t/which-asset-of-an-assembled-metahuman-contains-arkit-blendshapes/2675113 ; https://forums.unrealengine.com/t/community-tutorial-exporting-arkit-52-or-metahuman-263-expressions-with-specified-lod-from-ue5-6-dna-tutorial/2584068
- Character Creator 4 ARKit export: https://docs.nvidia.com/ace/omniverse-renderer-microservice/1.1/avatar-customization/reallusion-character-preparation.html ; https://www.reallusion.com/FeedBackTracker/Issue/A-checkbox-at-export-for-ARKit-eye-Look-blendshapes ; licence: https://reallusion.com/license/content.html ; https://www.reallusion.com/Content/EULA/EULA.htm
- Daz Face Mojo G9: https://www.daz3d.com/face-mojo--facial-mocap-retargeting-for-genesis-9 ; https://forum.daz3d.com/forums/discussion/613366/genesis-9-face-morphs-for-arkit-face-mocap
- Ready Player Me shutdown: https://techcrunch.com/2025/12/19/netflix-acquires-gaming-avatar-maker-ready-player-me/ ; https://roadtovr.com/netflix-acquires-xr-avatar-startup-ready-player-me/
- Avaturn: https://avaturn.me (pricing only via aggregators, e.g. https://www.goodfirms.co/software/avaturn)
- Photo → head: https://faceninja.net/ ; https://keenface.ai/ ; https://hyper3d.ai/features/chatavatar ; https://github.com/arturwyroslak/face-to-blendshape-3d
- VRM Perfect Sync: https://malaybaku.github.io/VMagicMirror/en/tips/perfect_sync ; https://booth.pm/en/items/4607357 ; https://superhivemarket.com/products/facekeys
- Free heads checked: https://dragonboots.gumroad.com/l/metahumanhead (study-only)
- Example paid ARKit heads: https://www.renderhub.com/sanyapust/lena-realistic-female-character-52-arkit-blendshapes

Caveats: a page-fetch helper failed, so the MetaHuman EULA text and several vendor pages were read only through search snippets and secondary reporting; licence specifics (MetaHuman, Reallusion Extended licences, Daz Interactive licence, Unity "Industry" clause) must be checked against the primary text before shipping. Size/performance numbers marked [est.] are estimates, not measured on an XR.
