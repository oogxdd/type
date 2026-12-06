"""ICT-FaceKit's neutral head → AvatarHead.usdz with ARKit-named blend shapes.

ICT-FaceKit (MIT, USC Institute for Creative Technologies) ships a neutral
mesh and one OBJ per expression with the same vertices. This writes one USD
mesh, its materials as plain colours (the kit has no textures), and each
expression as a UsdSkel
blend shape named the ARKit way: browDown_L → browDownLeft. The kit splits
browInnerUp and cheekPuff into _L/_R (the app drives both halves with
ARKit's one weight) and adds cheekRaiser and PupilDilate, which ARKit lacks.

Without Unreal's eye shaders: the helper eye meshes and the eyelash strips
(opaque without their alpha texture) go; the sclera loses the cap in front of
the iris (the cornea is see-through there), and the iris sphere inside shows
brown with a dark pupil.

Usage: build_head.py <FaceXModel dir> <out.usdz>
"""
import os
import sys
import tempfile

import numpy as np
from pxr import Gf, Sdf, Usd, UsdGeom, UsdShade, UsdSkel, UsdUtils, Vt

source, out = sys.argv[1], sys.argv[2]

KEEP = {
    "M_Face": (0.76, 0.58, 0.50), "M_BackHead": (0.76, 0.58, 0.50),
    "M_GumsTongue": (0.72, 0.34, 0.36), "M_Teeth": (0.90, 0.88, 0.82),
    "M_ScleraLeft": (0.93, 0.92, 0.90), "M_ScleraRight": (0.93, 0.92, 0.90),
    "M_IrisLeft": (0.25, 0.16, 0.10), "M_IrisRight": (0.25, 0.16, 0.10),
    "M_Pupil": (0.02, 0.02, 0.02),
}
ROUGHNESS = {"M_Face": 0.6, "M_BackHead": 0.6, "M_ScleraLeft": 0.2, "M_ScleraRight": 0.2,
             "M_IrisLeft": 0.15, "M_IrisRight": 0.15, "M_Pupil": 0.1, "M_Teeth": 0.5, "M_GumsTongue": 0.4}
# A wet layer on top (amount, roughness): the eyes catch the room's light as
# the cornea would, teeth and gums a little.
CLEARCOAT = {"M_ScleraLeft": (1.0, 0.03), "M_ScleraRight": (1.0, 0.03), "M_IrisLeft": (1.0, 0.03),
             "M_IrisRight": (1.0, 0.03), "M_Pupil": (1.0, 0.03), "M_Teeth": (0.1, 0.3),
             "M_GumsTongue": (0.6, 0.1)}
CORNEA = 1.0  # sclera cut in front of the iris, in iris radii
PUPIL = 0.4


def read_neutral(path):
    points, faces, materials = [], [], []
    material = None
    with open(path) as f:
        for line in f:
            if line.startswith("v "):
                points.append([float(x) for x in line.split()[1:4]])
            elif line.startswith("usemtl "):
                material = line.split()[1]
            elif line.startswith("f "):
                faces.append([int(token.split("/")[0]) - 1 for token in line.split()[1:]])
                materials.append(material)
    return np.array(points, dtype=np.float64), faces, materials


def read_points(path):
    with open(path) as f:
        return np.array([[float(x) for x in line.split()[1:4]] for line in f if line.startswith("v ")],
                        dtype=np.float64)


def normals(points, faces):
    result = np.zeros_like(points)
    for face in faces:  # fan triangulation, area-weighted
        a = points[face[0]]
        for i in range(1, len(face) - 1):
            n = np.cross(points[face[i]] - a, points[face[i + 1]] - a)
            for index in (face[0], face[i], face[i + 1]):
                result[index] += n
    length = np.linalg.norm(result, axis=1, keepdims=True)
    return result / np.maximum(length, 1e-12)


def arkit_name(name):
    if name.endswith("_L"):
        return name[:-2] + "Left"
    if name.endswith("_R"):
        return name[:-2] + "Right"
    return name


def eyes(points, faces, materials):
    """Cut the cornea out of each sclera; the middle of the iris becomes the pupil.

    The eyes look along +Z. The iris disc is the front of the iris mesh; faces
    are judged by how far their centre is from the disc's axis.
    """
    for side in ("Left", "Right"):
        sclera = sorted({v for f, m in zip(faces, materials) if m == "M_Sclera" + side for v in f})
        iris = np.array(sorted({v for f, m in zip(faces, materials) if m == "M_Iris" + side for v in f}))
        centre = (points[sclera].min(0) + points[sclera].max(0)) / 2
        offsets = points[iris] - centre
        front = points[iris][offsets[:, 2] / np.linalg.norm(offsets, axis=1) > np.cos(np.radians(20))]
        axis = front.mean(0)[:2]
        radius = np.linalg.norm(front[:, :2] - axis, axis=1).max()
        for i, (face, material) in enumerate(zip(faces, materials)):
            if material not in ("M_Sclera" + side, "M_Iris" + side):
                continue
            middle = points[face].mean(0)
            if middle[2] <= centre[2]:
                # Seen through the pupil's hole: dark.
                if material.startswith("M_Iris"):
                    materials[i] = "M_Pupil"
                continue
            off_axis = np.linalg.norm(middle[:2] - axis)
            if material.startswith("M_Sclera") and off_axis < radius * CORNEA:
                materials[i] = None
            elif material.startswith("M_Iris") and off_axis < radius * PUPIL:
                materials[i] = "M_Pupil"


neutral, faces, materials = read_neutral(os.path.join(source, "generic_neutral_mesh.obj"))
eyes(neutral, faces, materials)
kept = [i for i, m in enumerate(materials) if m in KEEP]
used = sorted({v for i in kept for v in faces[i]})
remap = {old: new for new, old in enumerate(used)}
faces = [[remap[v] for v in faces[i]] for i in kept]
materials = [materials[i] for i in kept]
used = np.array(used)
base = neutral[used]
# The kit is in centimetres, Y up, facing +Z.
print(f"{len(used)} vertices, {len(faces)} faces, bounds {base.min(0).round(1)} … {base.max(0).round(1)}")
base_normals = normals(base, faces)

shapes = []
for file in sorted(os.listdir(source)):
    if not file.endswith(".obj") or file.startswith(("generic_neutral", "identity")):
        continue
    points = read_points(os.path.join(source, file))[used]
    offsets = points - base
    moved = np.linalg.norm(offsets, axis=1)
    normal_offsets = normals(points, faces) - base_normals
    turned = np.linalg.norm(normal_offsets, axis=1)
    indices = np.nonzero((moved > 1e-4) | (turned > 1e-3))[0]
    if len(indices) == 0:
        continue
    shapes.append((arkit_name(file[:-4]), indices, offsets[indices], normal_offsets[indices]))
    print(f"  {arkit_name(file[:-4]):22s} {len(indices):6d} vertices, max {moved.max():.2f} cm")

with tempfile.TemporaryDirectory() as tmp:
    layer = os.path.join(tmp, "AvatarHead.usdc")
    stage = Usd.Stage.CreateNew(layer)
    UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.y)
    UsdGeom.SetStageMetersPerUnit(stage, 0.01)
    root = UsdSkel.Root.Define(stage, "/Avatar")
    stage.SetDefaultPrim(root.GetPrim())

    skeleton = UsdSkel.Skeleton.Define(stage, "/Avatar/Skeleton")
    skeleton.CreateJointsAttr(["root"])
    skeleton.CreateBindTransformsAttr(Vt.Matrix4dArray([Gf.Matrix4d(1)]))
    skeleton.CreateRestTransformsAttr(Vt.Matrix4dArray([Gf.Matrix4d(1)]))
    animation = UsdSkel.Animation.Define(stage, "/Avatar/Skeleton/Face")
    animation.CreateBlendShapesAttr([name for name, *_ in shapes])
    animation.CreateBlendShapeWeightsAttr(Vt.FloatArray([0.0] * len(shapes)))
    UsdSkel.BindingAPI.Apply(skeleton.GetPrim()).CreateAnimationSourceRel().SetTargets([animation.GetPath()])

    mesh = UsdGeom.Mesh.Define(stage, "/Avatar/Head")
    mesh.CreatePointsAttr(Vt.Vec3fArray.FromNumpy(base.astype(np.float32)))
    mesh.CreateFaceVertexCountsAttr([len(f) for f in faces])
    mesh.CreateFaceVertexIndicesAttr([v for f in faces for v in f])
    mesh.CreateNormalsAttr(Vt.Vec3fArray.FromNumpy(base_normals.astype(np.float32)))
    mesh.SetNormalsInterpolation(UsdGeom.Tokens.vertex)
    mesh.CreateSubdivisionSchemeAttr(UsdGeom.Tokens.none)
    mesh.CreateDoubleSidedAttr(False)
    lo, hi = base.min(0), base.max(0)
    mesh.CreateExtentAttr([Gf.Vec3f(*lo), Gf.Vec3f(*hi)])

    binding = UsdSkel.BindingAPI.Apply(mesh.GetPrim())
    binding.CreateSkeletonRel().SetTargets([skeleton.GetPath()])
    binding.CreateJointIndicesPrimvar(constant=True, elementSize=1).Set([0])
    binding.CreateJointWeightsPrimvar(constant=True, elementSize=1).Set([1.0])
    binding.CreateGeomBindTransformAttr(Gf.Matrix4d(1))
    targets = []
    for name, indices, offsets, normal_offsets in shapes:
        shape = UsdSkel.BlendShape.Define(stage, mesh.GetPath().AppendChild(name))
        shape.CreateOffsetsAttr(Vt.Vec3fArray.FromNumpy(offsets.astype(np.float32)))
        shape.CreateNormalOffsetsAttr(Vt.Vec3fArray.FromNumpy(normal_offsets.astype(np.float32)))
        shape.CreatePointIndicesAttr(Vt.IntArray.FromNumpy(indices.astype(np.int32)))
        targets.append(shape.GetPath())
    binding.CreateBlendShapesAttr([name for name, *_ in shapes])
    binding.CreateBlendShapeTargetsRel().SetTargets(targets)

    UsdGeom.Scope.Define(stage, "/Avatar/Materials")
    bindings = UsdShade.MaterialBindingAPI.Apply(mesh.GetPrim())
    for name, colour in KEEP.items():
        indices = [i for i, m in enumerate(materials) if m == name]
        if not indices:
            continue
        material = UsdShade.Material.Define(stage, f"/Avatar/Materials/{name}")
        shader = UsdShade.Shader.Define(stage, f"/Avatar/Materials/{name}/Surface")
        shader.CreateIdAttr("UsdPreviewSurface")
        shader.CreateInput("diffuseColor", Sdf.ValueTypeNames.Color3f).Set(Gf.Vec3f(*colour))
        shader.CreateInput("roughness", Sdf.ValueTypeNames.Float).Set(ROUGHNESS.get(name, 0.55))
        shader.CreateInput("metallic", Sdf.ValueTypeNames.Float).Set(0.0)
        if name in CLEARCOAT:
            amount, roughness = CLEARCOAT[name]
            shader.CreateInput("clearcoat", Sdf.ValueTypeNames.Float).Set(amount)
            shader.CreateInput("clearcoatRoughness", Sdf.ValueTypeNames.Float).Set(roughness)
        material.CreateSurfaceOutput().ConnectToSource(shader.ConnectableAPI(), "surface")
        subset = UsdShade.MaterialBindingAPI.CreateMaterialBindSubset(
            bindings, name, Vt.IntArray(indices), UsdGeom.Tokens.face)
        UsdShade.MaterialBindingAPI.Apply(subset.GetPrim()).Bind(material)
    bindings.SetMaterialBindSubsetsFamilyType(UsdGeom.Tokens.partition)

    stage.GetRootLayer().Save()
    if os.path.exists(out):
        os.remove(out)
    if not UsdUtils.CreateNewUsdzPackage(Sdf.AssetPath(layer), out):
        sys.exit("Could not write " + out)
print(f"{out}: {os.path.getsize(out) / 1e6:.1f} MB, {len(shapes)} blend shapes")
