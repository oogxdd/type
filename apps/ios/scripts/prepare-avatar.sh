#!/bin/bash
# Builds Resources/Avatar (not in git) for the AI call's face:
#   AvatarHead.usdz    ICT-FaceKit's neutral head (MIT) with ARKit-named blend shapes
#   Wav2ARKit.mlmodelc wav2arkit_cpu (Apache-2.0) in Core ML: speech → 52 blendshapes
# Downloads ~540 MB (pinned revisions, checked), needs uv; takes a few minutes.
# Then run xcodegen (prepare.sh does) so the project picks the folder up.
set -euo pipefail
IOS_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$IOS_DIR/.build/avatar"
OUT="$IOS_DIR/Resources/Avatar"
WAV2ARKIT="https://huggingface.co/myned-ai/wav2arkit_cpu/resolve/48b7d27a147d4dfcce4c8225b11209ce4cd76e05"
ICT="https://raw.githubusercontent.com/USC-ICT/ICT-FaceKit/da5f95a607f5e6b37755b38d3385d7f2853732e5/FaceXModel"
SHAPES="PupilDilate_L PupilDilate_R browDown_L browDown_R browInnerUp_L browInnerUp_R browOuterUp_L browOuterUp_R
cheekPuff_L cheekPuff_R cheekRaiser_L cheekRaiser_R cheekSquint_L cheekSquint_R eyeBlink_L eyeBlink_R eyeLookDown_L
eyeLookDown_R eyeLookIn_L eyeLookIn_R eyeLookOut_L eyeLookOut_R eyeLookUp_L eyeLookUp_R eyeSquint_L eyeSquint_R
eyeWide_L eyeWide_R jawForward jawLeft jawOpen jawRight mouthClose mouthDimple_L mouthDimple_R mouthFrown_L
mouthFrown_R mouthFunnel mouthLeft mouthLowerDown_L mouthLowerDown_R mouthPress_L mouthPress_R mouthPucker mouthRight
mouthRollLower mouthRollUpper mouthShrugLower mouthShrugUpper mouthSmile_L mouthSmile_R mouthStretch_L mouthStretch_R
mouthUpperUp_L mouthUpperUp_R noseSneer_L noseSneer_R generic_neutral_mesh"

mkdir -p "$WORK/model" "$WORK/ict" "$OUT"
if [[ ! -x "$WORK/venv/bin/python" ]]; then
  uv venv -q --python 3.12 "$WORK/venv"
  # coremltools 9.0 is tested with torch 2.7.
  VIRTUAL_ENV="$WORK/venv" uv pip install -q "torch==2.7.0" "torchvision==0.22.0" "coremltools==9.0" \
    "onnx==1.23.2" "onnx2torch==1.5.15" "onnxruntime==1.32.0" "usd-core==26.11" "numpy==2.5.5"
fi
PY="$WORK/venv/bin/python -I"

fetch() { # url file sha256
  if [[ ! -f "$2" ]] || ! echo "$3  $2" | shasum -a 256 -c --status; then
    curl -fsSL -o "$2" "$1"
    echo "$3  $2" | shasum -a 256 -c --status || { echo "Checksum mismatch: $2" >&2; exit 1; }
  fi
}
fetch "$WAV2ARKIT/wav2arkit_cpu.onnx" "$WORK/model/wav2arkit_cpu.onnx" \
  cdecbfad3915dd20b2f0718942d0b8894b2ee11edcc5a9a9da45d29a46af2ed9
fetch "$WAV2ARKIT/wav2arkit_cpu.onnx.data" "$WORK/model/wav2arkit_cpu.onnx.data" \
  c0f0364673c6e50be126b193e2b56809c16ac6bee4805aea9b8251ce53429bf8

# The commit pins the head; the shapes are plain geometry read by build_head.py.
for shape in $SHAPES; do
  [[ -s "$WORK/ict/$shape.obj" ]] || curl -fsSL -o "$WORK/ict/$shape.obj" "$ICT/$shape.obj"
done

# A Russian phrase to compare the conversion with the original, if macOS has the voice.
CHECK=""
if say -v Milena -o "$WORK/check.aiff" "Привет! Посмотрим, как двигаются губы, когда я говорю." 2>/dev/null; then
  afconvert -f WAVE -d LEI16@16000 -c 1 "$WORK/check.aiff" "$WORK/check.wav" && CHECK="$WORK/check.wav"
fi
rm -rf "$WORK/Wav2ARKit.mlpackage" "$OUT/Wav2ARKit.mlmodelc"
$PY "$IOS_DIR/scripts/avatar/convert_wav2arkit.py" "$WORK/model/wav2arkit_cpu.onnx" "$WORK/convert" \
  "$WORK/Wav2ARKit.mlpackage" $CHECK
xcrun coremlcompiler compile "$WORK/Wav2ARKit.mlpackage" "$OUT" >/dev/null
$PY "$IOS_DIR/scripts/avatar/build_head.py" "$WORK/ict" "$OUT/AvatarHead.usdz"
du -sh "$OUT"/*
