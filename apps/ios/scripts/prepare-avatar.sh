#!/bin/bash
# Builds Resources/Avatar (not in git) for the AI call's face:
#   AvatarHead.usdz    Microsoft Rocketbox's Female_Adult_07 (MIT): textured head and
#                      shoulders with ARKit's 52 blend shapes; --ict: ICT-FaceKit's
#                      untextured neutral head (MIT) instead
#   Rocketbox-LICENSE.md  its licence, shipped with it
#   Wav2ARKit.mlmodelc wav2arkit_cpu (Apache-2.0) in Core ML: speech → 52 blendshapes
#   Room.hdr           Poly Haven's "Photo Studio Loft Hall" (CC0, Sergej Majboroda): light
#   Backdrop.jpg       a blurred view of the same room behind the head
# Downloads ~640 MB (pinned revisions, checked), needs uv; the lip model takes
# about 10 minutes and is kept if it is there (--model converts it again).
# Then run xcodegen (prepare.sh does) so the project picks the folder up.
set -euo pipefail
IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$IOS_DIR/.build/avatar"
OUT="$IOS_DIR/Resources/Avatar"
WAV2ARKIT="https://huggingface.co/myned-ai/wav2arkit_cpu/resolve/48b7d27a147d4dfcce4c8225b11209ce4cd76e05"
POLYHAVEN="https://dl.polyhaven.org/file/ph-assets/HDRIs"
ROCKETBOX="https://raw.githubusercontent.com/microsoft/Microsoft-Rocketbox/0943055db6ec570bcef9f2c8b41c9e5467c808f9"
ICT="https://raw.githubusercontent.com/USC-ICT/ICT-FaceKit/da5f95a607f5e6b37755b38d3385d7f2853732e5/FaceXModel"
SHAPES="PupilDilate_L PupilDilate_R browDown_L browDown_R browInnerUp_L browInnerUp_R browOuterUp_L browOuterUp_R
cheekPuff_L cheekPuff_R cheekRaiser_L cheekRaiser_R cheekSquint_L cheekSquint_R eyeBlink_L eyeBlink_R eyeLookDown_L
eyeLookDown_R eyeLookIn_L eyeLookIn_R eyeLookOut_L eyeLookOut_R eyeLookUp_L eyeLookUp_R eyeSquint_L eyeSquint_R
eyeWide_L eyeWide_R jawForward jawLeft jawOpen jawRight mouthClose mouthDimple_L mouthDimple_R mouthFrown_L
mouthFrown_R mouthFunnel mouthLeft mouthLowerDown_L mouthLowerDown_R mouthPress_L mouthPress_R mouthPucker mouthRight
mouthRollLower mouthRollUpper mouthShrugLower mouthShrugUpper mouthSmile_L mouthSmile_R mouthStretch_L mouthStretch_R
mouthUpperUp_L mouthUpperUp_R noseSneer_L noseSneer_R generic_neutral_mesh"

MODEL=0 HEAD=rocketbox
for arg in "$@"; do
  case "$arg" in
    --model) MODEL=1 ;;
    --ict) HEAD=ict ;;
    *) echo "usage: $0 [--model] [--ict]" >&2; exit 2 ;;
  esac
done
[[ -d "$OUT/Wav2ARKit.mlmodelc" ]] || MODEL=1
mkdir -p "$WORK/model" "$WORK/ict" "$WORK/rocketbox" "$WORK/room" "$OUT"
if [[ ! -x "$WORK/venv/bin/python" ]]; then
  uv venv -q --python 3.12 "$WORK/venv"
  # coremltools 9.0 is tested with torch 2.7.
  VIRTUAL_ENV="$WORK/venv" uv pip install -q "torch==2.7.0" "torchvision==0.22.0" "coremltools==9.0" \
    "onnx==1.23.2" "onnx2torch==1.5.15" "onnxruntime==1.32.0" "usd-core==26.11" "numpy==2.5.5" \
    "pillow==13.0.0"
fi
PY="$WORK/venv/bin/python -I"

fetch() { # url file sha256
  if [[ ! -f "$2" ]] || ! echo "$3  $2" | shasum -a 256 -c --status; then
    curl -fsSL -o "$2" "$1"
    echo "$3  $2" | shasum -a 256 -c --status || { echo "Checksum mismatch: $2" >&2; exit 1; }
  fi
}


if [[ $MODEL == 1 ]]; then
  fetch "$WAV2ARKIT/wav2arkit_cpu.onnx" "$WORK/model/wav2arkit_cpu.onnx" \
    cdecbfad3915dd20b2f0718942d0b8894b2ee11edcc5a9a9da45d29a46af2ed9
  fetch "$WAV2ARKIT/wav2arkit_cpu.onnx.data" "$WORK/model/wav2arkit_cpu.onnx.data" \
    c0f0364673c6e50be126b193e2b56809c16ac6bee4805aea9b8251ce53429bf8
  # A Russian phrase to compare the conversion with the original, if macOS has the voice.
  CHECK=""
  if say -v Milena -o "$WORK/check.aiff" "Привет! Посмотрим, как двигаются губы, когда я говорю." 2>/dev/null; then
    afconvert -f WAVE -d LEI16@16000 -c 1 "$WORK/check.aiff" "$WORK/check.wav" && CHECK="$WORK/check.wav"
  fi
  rm -rf "$WORK/Wav2ARKit.mlpackage" "$OUT/Wav2ARKit.mlmodelc"
  $PY "$IOS_DIR/scripts/avatar/convert_wav2arkit.py" "$WORK/model/wav2arkit_cpu.onnx" "$WORK/convert" \
    "$WORK/Wav2ARKit.mlpackage" $CHECK
  xcrun coremlcompiler compile "$WORK/Wav2ARKit.mlpackage" "$OUT" >/dev/null
  # The intermediates are gigabytes.
  rm -rf "$WORK/convert" "$WORK/Wav2ARKit.mlpackage" "$WORK/model" "$WORK/check.aiff" "$WORK/check.wav"
fi

if [[ $HEAD == ict ]]; then
  # The commit pins the head; the shapes are plain geometry read by build_head.py.
  for shape in $SHAPES; do
    [[ -s "$WORK/ict/$shape.obj" ]] || curl -fsSL -o "$WORK/ict/$shape.obj" "$ICT/$shape.obj"
  done
  $PY "$IOS_DIR/scripts/avatar/build_head.py" "$WORK/ict" "$OUT/AvatarHead.usdz"
  rm -f "$OUT/Rocketbox-LICENSE.md"
else
  # The facial export carries the ARKit shapes; the textures are 2K TGAs.
  CHARACTER="$ROCKETBOX/Assets/Avatars/Adults/Female_Adult_07"
  fetch "$CHARACTER/Export/Female_Adult_07_facial.fbx" "$WORK/rocketbox/Female_Adult_07_facial.fbx" \
    88b359300657ea0efdbb34de7ab804db8b43c58b2dc143c62ed2615e75936fbc
  while read -r name sum; do
    fetch "$CHARACTER/Textures/f007_$name.tga" "$WORK/rocketbox/f007_$name.tga" "$sum"
  done <<'TEXTURES'
head_color 65e399a091d27b2e66f202ba3628c270f513f80a1ea5776771f5e9239ddeed15
head_normal 0e9ca730fe44b83bf5024673d8973ef5c0a04cc6817af42a27b4471c5bc3d5e5
head_specular d3f1ac4e0f26218e9a07eea3345c5b8b2d24b24a1daa06b9fcb45009ba0d9dd0
body_color 9a2e740bce46ff2e00c8a24074ee28a1d63198024d03718d5fde6cbfe7ef0fd3
body_normal 21a439db76068e88e9bec36cc32c678e339c13d23f897eb197711381daf272a9
opacity_color c7c59dfb5f79160ac7cb88091b7c3e9148f9868008915f35ebfe29dc34e917c1
TEXTURES
  fetch "$ROCKETBOX/LICENSE.md" "$WORK/rocketbox/LICENSE.md" \
    17474e386e0b9e1a700cc3d06b2b0882a2c376d9c6b49c7f8274409b8f8d2352
  $PY "$IOS_DIR/scripts/avatar/build_rocketbox.py" "$WORK/rocketbox/Female_Adult_07_facial.fbx" "$WORK/rocketbox" \
    f007 "$OUT/AvatarHead.usdz" 2> >(grep -v "_EnqueueDependency" >&2)
  cp "$WORK/rocketbox/LICENSE.md" "$OUT/Rocketbox-LICENSE.md"
fi

# The room: 1K HDR for image-based light (plenty for diffuse and soft
# reflections), the full tone-mapped photo for the backdrop.
fetch "$POLYHAVEN/hdr/1k/photo_studio_loft_hall_1k.hdr" "$WORK/room/loft_1k.hdr" \
  2243ac7b3418e0f4ade3a39ebf29856e6c581134ce8e557d9e6464ff15459513
fetch "$POLYHAVEN/extra/Tonemapped%20JPG/photo_studio_loft_hall.jpg" "$WORK/room/loft.jpg" \
  210b8bf84549782f208686d59a942957113dc91412613b3adfe91c773eca6f23
cp "$WORK/room/loft_1k.hdr" "$OUT/Room.hdr"
$PY "$IOS_DIR/scripts/avatar/build_room.py" "$WORK/room/loft.jpg" "$OUT/Backdrop.jpg" --centre 0.32 --fov 80
du -sh "$OUT"/*
