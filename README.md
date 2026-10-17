# pbrt-cs

A C# (.NET 10) port of [pbrt-v4](https://github.com/mmp/pbrt-v4)'s CPU renderer and tools, producing images that match the C++ version bit for bit (except that where sort keys tie, the kd-tree and the BVH's `middle` and `equal` split methods may order primitives differently). Ported by Claude Opus 5.5 at medium effort.

Licensed under the Apache License 2.0, the same as pbrt-v4, except for a few files derived from third-party code (see [THIRD_PARTY_LICENSES.md](THIRD_PARTY_LICENSES.md)).
