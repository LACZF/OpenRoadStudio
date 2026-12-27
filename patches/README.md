# Sub-repository patches

This repository is the independent OpenRoadStudio codebase.  Changes that have
to live in the upstream repositories are stored here as patch files instead of
local commits in those repositories:

| Patch | Repository | Base commit |
| --- | --- | --- |
| `openroad-flow-scripts.patch` | OpenROAD-flow-scripts root | `5d5989f675a395269150ddaa589afc99b3d52696` |
| `openroad.patch` | `tools/OpenROAD` | `93e80ffb10e39dc3ab0a8aca889c84f5a0ba8e3b` |
| `yosys.patch` | `tools/yosys` | `a5af9d690a43744bf6b2cc3dea2717c16b54621c` |

## Apply

Keep the sub-repositories on clean upstream commits first (`git reset --hard`
/ `git submodule update --init --recursive`), then run:

```sh
# From OpenRoadStudio/ohos (ORFS_ROOT can override the sibling checkout)
./patches/apply_patches.sh
```

The script checks each patch before applying it and skips patches that are
already applied.

## Updating submodule code

When the sub-repositories are updated and a patch no longer applies cleanly:

1. The apply script creates a new annotated tag in this repository
   (`patch-fail-YYYYmmdd-HHMMSS`) before changing anything.
2. Adapt the code and refresh the affected patch files against the new base
   commits.
3. Update the base commit table above and commit the adapted patches.

Keep the sub-repositories clean: do not commit local changes in
OpenROAD-flow-scripts, OpenROAD or yosys; turn them into patches here instead.
