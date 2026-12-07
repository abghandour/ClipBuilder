"""Builds the two Core ML models of the fighter tracker (docs/Fighter-Tracking-Plan.md).

  FighterBodyDetector.mlpackage  YOLOX-m person detector (Human-Art), 640x640, 8-bit weights, float32 compute.
                             Outputs boxes [1,8400,4] (x1,y1,x2,y2 in input pixels) and
                             scores [1,8400,80] (class 0 = person). NMS is done in Swift
                             (score > 0.3, IoU 0.65), because NonMaxSuppression does not convert.
  FighterBodyPose.mlpackage      RTMPose-m (body7), 256x192 crop, 17 COCO keypoints as SimCC
                             outputs simcc_x [1,17,384] and simcc_y [1,17,512] (split ratio 2).
                             Float16 except matmul/linear/norm ops, which stay float32: pure
                             float16 moved about 4% of joints by more than 5% of the frame height.

Input to both is BGR float32 [1,3,H,W]; outputs are float32. Detector: letterbox into 640x640 at the top left, pad 114,
no normalisation. Pose: affine crop of the box (padding 1.25, aspect 3:4), mean
(123.675,116.28,103.53) and std (58.395,57.12,57.375) on RGB order as rtmlib does.

Weights: ONNX exports from OpenMMLab's rtmlib model zoo (Apache-2.0 code). Check each model
card's licence before shipping.

usage: python -I scripts/convert_fighter_pose.py <out dir>
needs: torch onnx onnx2torch onnxslim coremltools onnxruntime numpy
"""
import os, sys, tempfile, urllib.request, zipfile
import numpy as np, onnx, onnxslim, torch, coremltools as ct
import onnxruntime as ort
from onnx import numpy_helper
from onnx.utils import extract_model
from onnx2torch import convert
from coremltools.optimize.coreml import OpLinearQuantizerConfig, OptimizationConfig, linear_quantize_weights

ZOO = "https://download.openmmlab.com/mmpose/v1/projects/rtmposev1/onnx_sdk/"
DETECTOR = ZOO + "yolox_m_8xb8-300e_humanart-c2c7a14a.zip"
POSE = ZOO + "rtmpose-m_simcc-body7_pt-body7_420e-256x192-e48f03d0_20230504.zip"
# Tensors in the detector graph just before its decode + NMS tail.
DETECTOR_CUT = ["1436", "1438"]
KEEP_FLOAT32 = {"reduce_sum", "reduce_mean", "sqrt", "real_div", "pow", "square", "rsqrt",
                "matmul", "linear", "sigmoid", "mul"}


def fetch(url, work):
    z = os.path.join(work, os.path.basename(url))
    urllib.request.urlretrieve(url, z)
    with zipfile.ZipFile(z) as f:
        name = next(n for n in f.namelist() if n.endswith(".onnx"))
        return f.extract(name, work)


def static(model):
    for i in model.graph.input:
        i.type.tensor_type.shape.dim[0].dim_value = 1
    model = onnxslim.slim(model)
    # onnx2torch cannot take a Clip whose min or max is omitted.
    for n in model.graph.node:
        if n.op_type == "Clip":
            while len(n.input) < 3:
                n.input.append("")
            for k, v in ((1, -65504.0), (2, 65504.0)):
                if n.input[k] == "":
                    name = f"{n.name}_bound{k}"
                    model.graph.initializer.append(numpy_helper.from_array(np.array(v, np.float32), name))
                    n.input[k] = name
    return model


def to_coreml(model, shape, precision, names):
    traced = torch.jit.trace(convert(model).eval(), torch.zeros(shape))
    return ct.convert(traced, inputs=[ct.TensorType(name="input", shape=shape, dtype=np.float32)],
                      outputs=[ct.TensorType(name=n, dtype=np.float32) for n in names],
                      compute_precision=precision, minimum_deployment_target=ct.target.macOS15)


def check(onnx_path, ml, shape, label, normalised=False):
    rng = np.random.default_rng(0)
    # The pose model sees mean/std-normalised crops; raw 0...255 overflows its float16 parts.
    x = (rng.standard_normal(shape) if normalised else rng.uniform(0, 255, shape)).astype(np.float32)
    ref = ort.InferenceSession(onnx_path).run(None, {"input": x})
    out = ml.predict({"input": x})
    got = [out[o.name] for o in ml.get_spec().description.output]
    for r, g in zip(ref, got):
        print(f"{label} {r.shape}: mean abs diff {float(np.abs(np.asarray(g) - r).mean()):.4g} (values {float(np.abs(r).mean()):.4g})")


def main(out):
    os.makedirs(out, exist_ok=True)
    with tempfile.TemporaryDirectory() as work:
        det_src = fetch(DETECTOR, work)
        cut = os.path.join(work, "detector-cut.onnx")
        extract_model(det_src, cut, ["input"], DETECTOR_CUT)
        det = static(onnx.load(cut))
        det_path = os.path.join(work, "detector-static.onnx"); onnx.save(det, det_path)
        # Float32 compute: with float32 inputs and outputs, float16 compute returns wrong boxes
        # (coremltools 9, 2026-12-04). The 8-bit weights keep the size down.
        ml = to_coreml(det, (1, 3, 640, 640), ct.precision.FLOAT32, ["boxes", "scores"])
        cfg = OptimizationConfig(global_config=OpLinearQuantizerConfig(mode="linear_symmetric", weight_threshold=2048))
        ml = linear_quantize_weights(ml, cfg)
        ml.short_description = "YOLOX-m person detector (Human-Art), 8-bit weights. Boxes before NMS."
        ml.save(os.path.join(out, "FighterBodyDetector.mlpackage"))
        check(det_path, ml, (1, 3, 640, 640), "detector")

        pose = static(onnx.load(fetch(POSE, work)))
        pose_path = os.path.join(work, "pose-static.onnx"); onnx.save(pose, pose_path)
        precision = ct.transform.FP16ComputePrecision(op_selector=lambda op: op.op_type not in KEEP_FLOAT32)
        ml = to_coreml(pose, (1, 3, 256, 192), precision, ["simcc_x", "simcc_y"])
        ml.short_description = "RTMPose-m (body7), 17 COCO keypoints as SimCC."
        ml.save(os.path.join(out, "FighterBodyPose.mlpackage"))
        check(pose_path, ml, (1, 3, 256, 192), "pose", normalised=True)


if __name__ == "__main__":
    main(sys.argv[1])
