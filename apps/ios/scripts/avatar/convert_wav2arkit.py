"""wav2arkit_cpu.onnx → Wav2ARKit.mlpackage (Core ML, one window of 1 s).

wav2arkit_cpu (myned-ai, Apache-2.0: wav2vec2-base-960h + LAM Audio2Expression)
turns 16 kHz mono audio into 52 ARKit blendshape weights at 30 fps. The app
runs it on 1 s windows (0.5 s of context, 0.5 s new), so the input shape is
fixed at 16 000 samples → 30 frames, which also lets Core ML plan for the
Neural Engine. Steps: fix the input shape; let ONNX Runtime fold the shape
arithmetic; turn off Reshape's `allowzero` (no shape here has a zero, and
onnx2torch refuses it); onnx2torch → TorchScript → Core ML (fp16 compute);
weights to int8 (402 MB → 96 MB). The result is checked against the
original ONNX model on `check.wav` if given, otherwise on synthetic audio.

Usage: convert_wav2arkit.py <wav2arkit_cpu.onnx> <work dir> <out .mlpackage> [check.wav]
"""
import os
import sys
import wave

import coremltools as ct
import numpy as np
import onnx
import onnx2torch
import onnxruntime as ort
import torch
from coremltools.optimize.coreml import OpLinearQuantizerConfig, OptimizationConfig, linear_quantize_weights

source, work, out = sys.argv[1], sys.argv[2], sys.argv[3]
check_wav = sys.argv[4] if len(sys.argv) > 4 else None
WINDOW = 16000
os.makedirs(work, exist_ok=True)

model = onnx.load(source)
for node in model.graph.node:
    if node.op_type == "Reshape":
        for attribute in node.attribute:
            if attribute.name == "allowzero":
                attribute.i = 0
for dim, value in zip(model.graph.input[0].type.tensor_type.shape.dim, (1, WINDOW)):
    dim.ClearField("dim_param")
    dim.dim_value = value
fixed = os.path.join(work, "fixed.onnx")
onnx.save(model, fixed, save_as_external_data=True, all_tensors_to_one_file=True, location="fixed.onnx.data")

folded = os.path.join(work, "folded.onnx")
options = ort.SessionOptions()
options.graph_optimization_level = ort.GraphOptimizationLevel.ORT_ENABLE_BASIC
options.optimized_model_filepath = folded
options.add_session_config_entry("session.optimized_model_external_initializers_file_name", "folded.onnx.data")
options.add_session_config_entry("session.optimized_model_external_initializers_min_size_in_bytes", "1024")
ort.InferenceSession(fixed, options, providers=["CPUExecutionProvider"])

net = onnx2torch.convert(folded).eval()
example = torch.zeros(1, WINDOW)
with torch.no_grad():
    traced = torch.jit.trace(net, example, check_trace=False)
mlmodel = ct.convert(
    traced,
    inputs=[ct.TensorType(name="audio", shape=(1, WINDOW), dtype=np.float32)],
    outputs=[ct.TensorType(name="blendshapes", dtype=np.float32)],
    convert_to="mlprogram",
    minimum_deployment_target=ct.target.iOS18,
    compute_precision=ct.precision.FLOAT16,
)
mlmodel = linear_quantize_weights(
    mlmodel, OptimizationConfig(global_config=OpLinearQuantizerConfig(mode="linear_symmetric", dtype="int8")))
mlmodel.short_description = ("wav2arkit_cpu: 1 s of 16 kHz mono speech (floats in -1…1) to 30 frames "
                             "of 52 ARKit blendshape weights.")
mlmodel.author = "myned-ai (wav2arkit_cpu), from facebook/wav2vec2-base-960h and 3DAIGC/LAM_audio2exp"
mlmodel.license = "Apache-2.0"
mlmodel.save(out)

if check_wav:
    with wave.open(check_wav) as file:
        assert file.getframerate() == 16000 and file.getnchannels() == 1 and file.getsampwidth() == 2
        audio = np.frombuffer(file.readframes(file.getnframes()), dtype=np.int16).astype(np.float32) / 32768
else:
    rng = np.random.default_rng(0)
    t = np.arange(16000 * 6) / 16000
    audio = (0.2 * np.sin(2 * np.pi * 180 * t) * (np.sin(2 * np.pi * 3 * t) > 0)
             + 0.02 * rng.standard_normal(len(t))).astype(np.float32)
reference = ort.InferenceSession(source, providers=["CPUExecutionProvider"])
errors = []
for start in range(0, len(audio) - WINDOW, WINDOW // 2):
    window = audio[start:start + WINDOW]
    want = reference.run(None, {"audio_waveform": window[None]})[0][0]
    got = mlmodel.predict({"audio": window[None]})["blendshapes"][0]
    errors.append(np.abs(got - want))
error = np.concatenate(errors)
print(f"Core ML vs ONNX: mean |diff| {error.mean():.4f}, max {error.max():.3f}")
if error.mean() > 0.01:
    sys.exit("The converted model differs too much from the original.")
