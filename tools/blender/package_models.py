"""Packs the Blender output as ARKit .usdz files and checks them (docs/AIM_AND_VISUALS.md §7.1).

    python3 tools/blender/package_models.py <dir>

For each <name>.usdc in <dir>: sets the stage to Y up and metres (the geometry is already
turned Y up by models.py), makes sure it has a default prim, packs <name>.usdz with Pixar's
ARKit packager, runs USD's validators for packages, shading, geometry and stage metadata,
and checks the size and the bounding box (so a wrong up axis fails here, not on the phone).
Needs the PyPI package usd-core (26.11 checked).
Exits 1 on any failure.
"""

import os
import sys

from pxr import Usd, UsdGeom, UsdUtils, UsdValidation

MAX_BYTES = 2 * 1024 * 1024
# name -> (min, max) of the bounding box size in metres along x, y (up), z (front).
EXPECTED = {
    "target_outlaw": ((0.55, 0.75), (0.95, 1.10), (0.02, 0.08)),
    "dummy": ((0.85, 1.00), (0.90, 1.00), (0.30, 0.45)),
    "dummy_base": ((0.40, 0.48), (0.30, 0.34), (0.40, 0.48)),
}


def package(directory, name):
    usdc = os.path.join(directory, name + ".usdc")
    usdz = os.path.join(directory, name + ".usdz")
    stage = Usd.Stage.Open(usdc)
    UsdGeom.SetStageUpAxis(stage, UsdGeom.Tokens.y)
    UsdGeom.SetStageMetersPerUnit(stage, 1.0)
    if not stage.GetDefaultPrim():
        roots = list(stage.GetPseudoRoot().GetChildren())
        if not roots:
            print(f"{name}: empty stage")
            return False
        stage.SetDefaultPrim(roots[0])
    stage.GetRootLayer().Save()

    if os.path.exists(usdz):
        os.remove(usdz)
    if not UsdUtils.CreateNewARKitUsdzPackage(usdc, usdz):
        print(f"{name}: packaging failed")
        return False

    ok = True
    context = UsdValidation.ValidationContext(
        keywords=["UsdzValidators", "UsdShadeValidators", "UsdGeomValidators", "UsdCoreValidators"])
    for error in context.Validate(Usd.Stage.Open(usdz)):
        is_error = error.GetType() == UsdValidation.ValidationErrorType.Error
        print(f"{name}: {'error' if is_error else 'note'}: {error.GetMessage()}")
        ok = ok and not is_error

    size = os.path.getsize(usdz)
    print(f"{name}.usdz: {size} bytes")
    if size > MAX_BYTES:
        print(f"{name}: larger than {MAX_BYTES} bytes")
        ok = False

    if name in EXPECTED:
        packed = Usd.Stage.Open(usdz)
        cache = UsdGeom.BBoxCache(Usd.TimeCode.Default(), [UsdGeom.Tokens.default_])
        box = cache.ComputeWorldBound(packed.GetPseudoRoot()).ComputeAlignedRange()
        extent = box.GetSize()
        print(f"{name}: size x {extent[0]:.3f} y {extent[1]:.3f} z {extent[2]:.3f}, "
              f"min y {box.GetMin()[1]:.3f}")
        for axis, (low, high) in zip("xyz", EXPECTED[name]):
            value = extent["xyz".index(axis)]
            if not (low <= value <= high):
                print(f"{name}: {axis} size {value:.3f} outside {low}..{high}")
                ok = False
    return ok


def main():
    directory = sys.argv[1] if len(sys.argv) > 1 else "build/models"
    names = sorted(f[:-5] for f in os.listdir(directory) if f.endswith(".usdc"))
    if not names:
        print("no .usdc files in", directory)
        sys.exit(1)
    results = [package(directory, name) for name in names]
    for picture in ("hand_cocked.png", "hand_fired.png"):
        path = os.path.join(directory, picture)
        if not os.path.exists(path) or os.path.getsize(path) < 1000:
            print("missing or empty:", picture)
            results.append(False)
    sys.exit(0 if all(results) else 1)


main()
