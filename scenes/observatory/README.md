# The Winter Transit

A clockwork solar system turns above an astronomer's desk. All models, the starry landscape, the paper chart and the two luminous sphere maps were created for this scene. It has no external asset dependencies.

Run the following from this directory with a PBRT executable on your path.

```sh
pbrt observatory.pbrt
```

The default is a 1280 × 800 RGB EXR named `observatory.exr`, rendered with `volpath` at 64 samples per pixel. For a small coverage run, keep all files together and create a separate entry point in the same directory.

```sh
sed 's/xresolution" 1280/xresolution" 128/;s/yresolution" 800/yresolution" 80/;s/observatory.exr/preview.exr/' observatory.pbrt > preview.pbrt
pbrt --spp 4 preview.pbrt
```

Change the camera, sampler, filter or integrator in the entry point. The included `world.pbrt` holds all shared geometry, lighting and materials. Keep `volpath` for the volumes and subsurface scattering. PBRT’s ordinary `path` integrator omits subsurface scattering.

| Subject | Features exercised |
| --- | --- |
| Orrery and telescope | Annular disks, cylinders, clipped spheres, instanced meshes, time-varying transforms, subsurface scattering, thin glass and anisotropic metals |
| Sky, Sun and lamp | Image-based area emission, blackbody and RGB emitters, distant, infinite, point and spot lights, homogeneous scattering and a Loop subdivision finial |
| Books and clockwork | Coated conductors and coated diffuse materials, filtered material mixing, procedural inlays, wood grain, checkerboard and bump mapping |
| Sky chart, compass and quill | Bilinear patch with UVs, EWA image filtering, diffuse transmission, triangle meshes, cubic Bézier curves and hair scattering |
| Crystal | Closed ASCII PLY mesh, dispersive dielectric and a heterogeneous density grid |
