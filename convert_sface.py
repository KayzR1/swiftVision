"""One-time conversion: SFace (ONNX) -> Core ML, so the Swift app can run it natively."""
import numpy as np
import onnx
import onnxruntime as ort
import torch
import coremltools as ct
from onnx2torch import convert

ONNX_PATH = "face_recognition_sface_2021dec.onnx"

# ONNX -> PyTorch -> Core ML
torch_model = convert(onnx.load(ONNX_PATH)).eval()
example = torch.rand(1, 3, 112, 112) * 255
traced = torch.jit.trace(torch_model, example)

mlmodel = ct.convert(
    traced,
    inputs=[ct.TensorType(name="data", shape=(1, 3, 112, 112))],
    convert_to="mlprogram",
    compute_precision=ct.precision.FLOAT32,   # keep full accuracy for face matching
    minimum_deployment_target=ct.target.macOS13,
)
mlmodel.save("SFace.mlpackage")
print("Saved SFace.mlpackage")

# Check the converted model gives the same answers as the original
x = (np.random.rand(1, 3, 112, 112) * 255).astype(np.float32)
onnx_out = ort.InferenceSession(ONNX_PATH).run(None, {ort.InferenceSession(ONNX_PATH).get_inputs()[0].name: x})[0].flatten()
coreml_out = list(mlmodel.predict({"data": x}).values())[0].flatten()
cos = np.dot(onnx_out, coreml_out) / (np.linalg.norm(onnx_out) * np.linalg.norm(coreml_out))
print(f"Match between ONNX and Core ML: {cos:.5f} (should be ~1.00000)")