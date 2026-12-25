// nanovdb2pbrt.cpp
// pbrt is Copyright(c) 1998-2023 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/pbrt.h>

#include <pbrt/media.h>
#include <pbrt/util/args.h>

#include <nanovdb/NanoVDB.h>
#define NANOVDB_USE_ZIP 1
#include <nanovdb/util/IO.h>
#include <nanovdb/util/GridHandle.h>
#include <nanovdb/util/SampleFromVoxels.h>

#include <stdio.h>
#include <vector>

using namespace pbrt;

template <typename Buffer>
static nanovdb::GridHandle<Buffer> readGrid(const std::string &filename,
                                            const std::string &gridName,
                                            Allocator alloc) {
    NanoVDBBuffer buf(alloc);
    nanovdb::GridHandle<Buffer> grid;
    try {
        grid =
            nanovdb::io::readGrid<Buffer>(filename, gridName, 0 /* not verbose */, buf);
    } catch (const std::exception &e) {
        ErrorExit("nanovdb: %s: %s", filename, e.what());
    }

    if (grid) {
        if (!grid.gridMetaData()->isFogVolume() && !grid.gridMetaData()->isUnknown())
            ErrorExit("%s: \"%s\" isn't a FogVolume grid?", filename, gridName);

        LOG_VERBOSE("%s: found %d \"%s\" voxels", filename,
                    grid.gridMetaData()->activeVoxelCount(), gridName);
    }

    return grid;
}

static void usage(const std::string &msg = {}) {
    if (!msg.empty())
        fprintf(stderr, "nanovdb2pbrt: %s\n\n", msg.c_str());

    fprintf(stderr,
            R"(usage: nanovdb2pbrt [<options>] <filename.nvdb>

Options:
  --grid <name>        Name of grid to extract. Default: "density"
  --downsample <n>     Downsample grid by 2^n in each dimension. Default: 0
)");
    exit(msg.empty() ? 0 : 1);
}

int main(int argc, char *argv[]) {
    std::vector<std::string> args = GetCommandLineArguments(argv);

    auto onError = [](const std::string &err) {
        usage(err);
        exit(1);
    };

    std::string filename;
    std::string grid = "density";
    int downsample = 0;
    for (auto iter = args.begin(); iter != args.end(); ++iter) {
        if ((*iter)[0] != '-') {
            if (filename.empty())
                filename = *iter;
            else {
                usage();
                exit(1);
            }
        } else if (ParseArg(&iter, args.end(), "downsample", &downsample, onError) ||
                   ParseArg(&iter, args.end(), "grid", &grid, onError)) {
            // success
        } else {
            usage();
            exit(1);
        }
    }

    if (filename.empty())
        usage("must specify a nanovdb filename");
    if (downsample < 0)
        usage("--downsample must be non-negative");

    Allocator alloc;
    nanovdb::GridHandle<NanoVDBBuffer> nanoGrid =
        readGrid<NanoVDBBuffer>(filename, grid, alloc);
    if (!nanoGrid)
        ErrorExit("%s: didn't find \"%s\" grid.", filename, grid);
    const nanovdb::FloatGrid *floatGrid = nanoGrid.grid<float>();
    if (!floatGrid)
        ErrorExit("%s: \"%s\" grid does not contain float values.", filename, grid);

    nanovdb::BBox<nanovdb::Vec3R> bbox = floatGrid->worldBBox();
    Bounds3f bounds(Point3f(bbox.min()[0], bbox.min()[1], bbox.min()[2]),
                    Point3f(bbox.max()[0], bbox.max()[1], bbox.max()[2]));

    std::vector<Float> values;

    int64_t x0 = floatGrid->indexBBox().min()[0];
    int64_t x1 = int64_t(floatGrid->indexBBox().max()[0]) + 1;
    int64_t y0 = floatGrid->indexBBox().min()[1];
    int64_t y1 = int64_t(floatGrid->indexBBox().max()[1]) + 1;
    int64_t z0 = floatGrid->indexBBox().min()[2];
    int64_t z1 = int64_t(floatGrid->indexBBox().max()[2]) + 1;

    int64_t step = (downsample > 0) ? (int64_t(1) << std::min(downsample, 30)) : 1;
    int64_t nx = (1 + x1 - x0 + step - 1) / step;
    int64_t ny = (1 + y1 - y0 + step - 1) / step;
    int64_t nz = (1 + z1 - z0 + step - 1) / step;

    if (step == 1) {
        for (int64_t z = z0; z <= z1; ++z)
            for (int64_t y = y0; y <= y1; ++y)
                for (int64_t x = x0; x <= x1; ++x)
                    values.push_back(floatGrid->tree().getValue(
                        {int(x), int(y), int(z)}));
    } else {
        for (int64_t z = z0; z <= z1; z += step) {
            int64_t ze = std::min(z + step - 1, z1);
            for (int64_t y = y0; y <= y1; y += step) {
                int64_t ye = std::min(y + step - 1, y1);
                for (int64_t x = x0; x <= x1; x += step) {
                    int64_t xe = std::min(x + step - 1, x1);
                    double acc = 0.0;
                    int64_t nBox = 0;
                    for (int64_t zz = z; zz <= ze; ++zz)
                        for (int64_t yy = y; yy <= ye; ++yy)
                            for (int64_t xx = x; xx <= xe; ++xx) {
                                acc += double(floatGrid->tree().getValue(
                                    {int(xx), int(yy), int(zz)}));
                                ++nBox;
                            }
                    values.push_back(nBox > 0 ? Float(float(acc / double(nBox)))
                                              : Float(0));
                }
            }
        }
    }

    printf("\"integer nx\" %lld \"integer ny\" %lld  \"integer nz\" %lld\n",
           (long long)nx, (long long)ny, (long long)nz);
    printf("\t\"point3 p0\" [ %f %f %f ] \"point3 p1\" [ %f %f %f ]\n",
           bounds.pMin.x, bounds.pMin.y, bounds.pMin.z,
           bounds.pMax.x, bounds.pMax.y, bounds.pMax.z);
    printf("\t\"float %s\" [\n", grid.c_str());
    for (size_t i = 0; i < values.size(); ++i) {
        Float d = values[i];
        if (d == 0) printf("0 ");
        else printf("%f ", d);
        if ((i % 20) == 19) printf("\n");
    }
    printf("]\n");
}


