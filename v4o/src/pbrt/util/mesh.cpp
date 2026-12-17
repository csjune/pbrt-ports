// pbrt is Copyright(c) 1998-2020 Matt Pharr, Wenzel Jakob, and Greg Humphreys.
// The pbrt source code is licensed under the Apache License, Version 2.0.
// SPDX: Apache-2.0

#include <pbrt/util/mesh.h>

#include <pbrt/util/buffercache.h>
#include <pbrt/util/check.h>
#include <pbrt/util/error.h>
#include <pbrt/util/log.h>
#include <pbrt/util/print.h>
#include <pbrt/util/stats.h>
#include <pbrt/util/transform.h>

#include <rply/rply.h>

#include <cstdio>
#include <cstdlib>
#include <cstring>

namespace pbrt {

namespace {

static void TransformPoints(std::vector<Point3f> &p, const Transform &xform) {
    if (p.empty() || xform.IsIdentity())
        return;
    const SquareMatrix<4> &m = xform.GetMatrix();
    const bool isAffine =
        (m[3][0] == 0 && m[3][1] == 0 && m[3][2] == 0 && m[3][3] == 1);
    auto run = [&](int64_t start, int64_t end) {
        if (isAffine) {
            Float m00 = m[0][0], m01 = m[0][1], m02 = m[0][2], m03 = m[0][3];
            Float m10 = m[1][0], m11 = m[1][1], m12 = m[1][2], m13 = m[1][3];
            Float m20 = m[2][0], m21 = m[2][1], m22 = m[2][2], m23 = m[2][3];
            for (int64_t i = start; i < end; ++i) {
                Point3f pt = p[i];
                p[i] = Point3f(m00 * pt.x + m01 * pt.y + m02 * pt.z + m03,
                               m10 * pt.x + m11 * pt.y + m12 * pt.z + m13,
                               m20 * pt.x + m21 * pt.y + m22 * pt.z + m23);
            }
        } else {
            for (int64_t i = start; i < end; ++i)
                p[i] = xform(p[i]);
        }
    };
    if (p.size() >= 16384 && RunningThreads() > 1)
        ParallelFor(0, int64_t(p.size()), run);
    else
        run(0, int64_t(p.size()));
}

static void TransformNormals(std::vector<Normal3f> &n, const Transform &xform,
                             bool reverseOrientation) {
    if (n.empty())
        return;
    const bool isIdentity = xform.IsIdentity();
    if (isIdentity && !reverseOrientation)
        return;
    auto run = [&](int64_t start, int64_t end) {
        if (isIdentity) {
            for (int64_t i = start; i < end; ++i)
                n[i] = -n[i];
        } else {
            const SquareMatrix<4> &mInv = xform.GetInverseMatrix();
            Float m00 = mInv[0][0], m10 = mInv[1][0], m20 = mInv[2][0];
            Float m01 = mInv[0][1], m11 = mInv[1][1], m21 = mInv[2][1];
            Float m02 = mInv[0][2], m12 = mInv[1][2], m22 = mInv[2][2];
            if (reverseOrientation) {
                for (int64_t i = start; i < end; ++i) {
                    Normal3f nn = n[i];
                    n[i] = Normal3f(-(m00 * nn.x + m10 * nn.y + m20 * nn.z),
                                    -(m01 * nn.x + m11 * nn.y + m21 * nn.z),
                                    -(m02 * nn.x + m12 * nn.y + m22 * nn.z));
                }
            } else {
                for (int64_t i = start; i < end; ++i) {
                    Normal3f nn = n[i];
                    n[i] = Normal3f(m00 * nn.x + m10 * nn.y + m20 * nn.z,
                                    m01 * nn.x + m11 * nn.y + m21 * nn.z,
                                    m02 * nn.x + m12 * nn.y + m22 * nn.z);
                }
            }
        }
    };
    if (n.size() >= 16384 && RunningThreads() > 1)
        ParallelFor(0, int64_t(n.size()), run);
    else
        run(0, int64_t(n.size()));
}

static void TransformVectors(std::vector<Vector3f> &s, const Transform &xform) {
    if (s.empty() || xform.IsIdentity())
        return;
    const SquareMatrix<4> &m = xform.GetMatrix();
    Float m00 = m[0][0], m01 = m[0][1], m02 = m[0][2];
    Float m10 = m[1][0], m11 = m[1][1], m12 = m[1][2];
    Float m20 = m[2][0], m21 = m[2][1], m22 = m[2][2];
    auto run = [&](int64_t start, int64_t end) {
        for (int64_t i = start; i < end; ++i) {
            Vector3f v = s[i];
            s[i] = Vector3f(m00 * v.x + m01 * v.y + m02 * v.z,
                            m10 * v.x + m11 * v.y + m12 * v.z,
                            m20 * v.x + m21 * v.y + m22 * v.z);
        }
    };
    if (s.size() >= 16384 && RunningThreads() > 1)
        ParallelFor(0, int64_t(s.size()), run);
    else
        run(0, int64_t(s.size()));
}

}  // namespace

STAT_RATIO("Geometry/Triangles per mesh", nTris, nTriMeshes);
STAT_MEMORY_COUNTER("Memory/Triangles", triangleBytes);

// TriangleMesh Method Definitions
TriangleMesh::TriangleMesh(const Transform &renderFromObject, bool reverseOrientation,
                           std::vector<int> indices, std::vector<Point3f> p,
                           std::vector<Vector3f> s, std::vector<Normal3f> n,
                           std::vector<Point2f> uv, std::vector<int> faceIndices,
                           Allocator alloc)
    : nTriangles(indices.size() / 3), nVertices(p.size()) {
    CHECK_EQ((indices.size() % 3), 0);
    ++nTriMeshes;
    nTris += nTriangles;
    triangleBytes += sizeof(*this);
    // Initialize mesh _vertexIndices_
    vertexIndices = intBufferCache->LookupOrAdd(indices, alloc);

    // Transform mesh vertices to rendering space and initialize mesh _p_
    TransformPoints(p, renderFromObject);
    this->p = point3BufferCache->LookupOrAdd(p, alloc);

    // Remainder of _TriangleMesh_ constructor
    this->reverseOrientation = reverseOrientation;
    this->transformSwapsHandedness = renderFromObject.SwapsHandedness();

    if (!uv.empty()) {
        CHECK_EQ(nVertices, uv.size());
        this->uv = point2BufferCache->LookupOrAdd(uv, alloc);
    }
    if (!n.empty()) {
        CHECK_EQ(nVertices, n.size());
        TransformNormals(n, renderFromObject, reverseOrientation);
        this->n = normal3BufferCache->LookupOrAdd(n, alloc);
    }
    if (!s.empty()) {
        CHECK_EQ(nVertices, s.size());
        TransformVectors(s, renderFromObject);
        this->s = vector3BufferCache->LookupOrAdd(s, alloc);
    }

    if (!faceIndices.empty()) {
        CHECK_EQ(nTriangles, faceIndices.size());
        this->faceIndices = intBufferCache->LookupOrAdd(faceIndices, alloc);
    }

    // Make sure that we don't have too much stuff to be using integers to
    // index into things.
    CHECK_LE(p.size(), std::numeric_limits<int>::max());
    // We could be clever and check indices.size() / 3 if we were careful
    // to promote to a 64-bit int before multiplying by 3 when we look up
    // in the indices array...
    CHECK_LE(indices.size(), std::numeric_limits<int>::max());
}

void TriangleMesh::ReleasePositions() const {
    if (p) {
        point3BufferCache->ReleasePositions(p, nVertices);
        p = nullptr;
    }
}

std::string TriangleMesh::ToString() const {
    std::string np = "(nullptr)";
    return StringPrintf(
        "[ TriangleMesh reverseOrientation: %s transformSwapsHandedness: %s "
        "nTriangles: %d nVertices: %d vertexIndices: %s p: %s n: %s "
        "s: %s uv: %s faceIndices: %s ]",
        reverseOrientation, transformSwapsHandedness, nTriangles, nVertices,
        vertexIndices ? StringPrintf("%s", pstd::MakeSpan(vertexIndices, 3 * nTriangles))
                      : np,
        p ? StringPrintf("%s", pstd::MakeSpan(p, nVertices)) : np,
        n ? StringPrintf("%s", pstd::MakeSpan(n, nVertices)) : np,
        s ? StringPrintf("%s", pstd::MakeSpan(s, nVertices)) : np,
        uv ? StringPrintf("%s", pstd::MakeSpan(uv, nVertices)) : np,
        faceIndices ? StringPrintf("%s", pstd::MakeSpan(faceIndices, nTriangles)) : np);
}

static void PlyErrorCallback(p_ply, const char *message) {
    Error("PLY writing error: %s", message);
}

bool TriangleMesh::WritePLY(std::string filename) const {
    if (s)
        Warning(R"(%s: PLY mesh will be missing tangent vectors "S".)", filename);

    return pbrt::WritePLY(
        filename, pstd::span<const int>(vertexIndices, 3 * nTriangles),
        pstd::span<const int>(), pstd::span<const Point3f>(p, nVertices),
        pstd::span<const Normal3f>(n, n ? nVertices : 0),
        pstd::span<const Point2f>(uv, uv ? nVertices : 0),
        pstd::span<const int>(faceIndices, faceIndices ? nTriangles : 0));
}

bool WritePLY(std::string filename, pstd::span<const int> triIndices,
              pstd::span<const int> quadIndices, pstd::span<const Point3f> p,
              pstd::span<const Normal3f> n, pstd::span<const Point2f> uv,
              pstd::span<const int> faceIndices) {
    p_ply plyFile =
        ply_create(filename.c_str(), PLY_DEFAULT, PlyErrorCallback, 0, nullptr);
    if (!plyFile)
        return false;

    int nVertices = p.size();
    ply_add_element(plyFile, "vertex", nVertices);
    ply_add_scalar_property(plyFile, "x", PLY_FLOAT);
    ply_add_scalar_property(plyFile, "y", PLY_FLOAT);
    ply_add_scalar_property(plyFile, "z", PLY_FLOAT);
    if (!n.empty()) {
        ply_add_scalar_property(plyFile, "nx", PLY_FLOAT);
        ply_add_scalar_property(plyFile, "ny", PLY_FLOAT);
        ply_add_scalar_property(plyFile, "nz", PLY_FLOAT);
    }
    if (!uv.empty()) {
        ply_add_scalar_property(plyFile, "u", PLY_FLOAT);
        ply_add_scalar_property(plyFile, "v", PLY_FLOAT);
    }

    int nTriangles = triIndices.size() / 3, nQuads = quadIndices.size() / 4;
    ply_add_element(plyFile, "face", nTriangles + nQuads);
    ply_add_list_property(plyFile, "vertex_indices", PLY_UINT8, PLY_INT);
    if (!faceIndices.empty())
        ply_add_scalar_property(plyFile, "face_indices", PLY_INT);

    ply_write_header(plyFile);

    for (int i = 0; i < nVertices; ++i) {
        ply_write(plyFile, p[i].x);
        ply_write(plyFile, p[i].y);
        ply_write(plyFile, p[i].z);
        if (!n.empty()) {
            ply_write(plyFile, n[i].x);
            ply_write(plyFile, n[i].y);
            ply_write(plyFile, n[i].z);
        }
        if (!uv.empty()) {
            ply_write(plyFile, uv[i].x);
            ply_write(plyFile, uv[i].y);
        }
    }

    for (int i = 0; i < nTriangles; ++i) {
        ply_write(plyFile, 3);
        ply_write(plyFile, triIndices[3 * i]);
        ply_write(plyFile, triIndices[3 * i + 1]);
        ply_write(plyFile, triIndices[3 * i + 2]);
        if (!faceIndices.empty())
            ply_write(plyFile, faceIndices[i]);
    }
    for (int i = 0; i < nQuads; ++i) {
        ply_write(plyFile, 4);
        ply_write(plyFile, quadIndices[4 * i]);
        ply_write(plyFile, quadIndices[4 * i + 1]);
        ply_write(plyFile, quadIndices[4 * i + 2]);
        ply_write(plyFile, quadIndices[4 * i + 3]);
        if (!faceIndices.empty())
            ply_write(plyFile, faceIndices[i]);
    }

    ply_close(plyFile);
    return true;
}

STAT_RATIO("Geometry/Bilinear patches per mesh", nBlps, nBilinearMeshes);
STAT_MEMORY_COUNTER("Memory/Bilinear patches", blpBytes);

BilinearPatchMesh::BilinearPatchMesh(const Transform &renderFromObject,
                                     bool reverseOrientation, std::vector<int> indices,
                                     std::vector<Point3f> P, std::vector<Normal3f> N,
                                     std::vector<Point2f> UV, std::vector<int> fIndices,
                                     PiecewiseConstant2D *imageDist, Allocator alloc)
    : reverseOrientation(reverseOrientation),
      transformSwapsHandedness(renderFromObject.SwapsHandedness()),
      nPatches(indices.size() / 4),
      nVertices(P.size()),
      imageDistribution(imageDist) {
    CHECK_EQ((indices.size() % 4), 0);
    ++nBilinearMeshes;
    nBlps += nPatches;

    // Make sure that we don't have too much stuff to be using integers to
    // index into things.
    CHECK_LE(P.size(), std::numeric_limits<int>::max());
    CHECK_LE(indices.size(), std::numeric_limits<int>::max());

    vertexIndices = intBufferCache->LookupOrAdd(indices, alloc);

    blpBytes += sizeof(*this);

    // Transform mesh vertices to rendering space
    TransformPoints(P, renderFromObject);
    p = point3BufferCache->LookupOrAdd(P, alloc);

    // Copy _UV_ and _N_ vertex data, if present
    if (!UV.empty()) {
        CHECK_EQ(nVertices, UV.size());
        uv = point2BufferCache->LookupOrAdd(UV, alloc);
    }
    if (!N.empty()) {
        CHECK_EQ(nVertices, N.size());
        TransformNormals(N, renderFromObject, reverseOrientation);
        n = normal3BufferCache->LookupOrAdd(N, alloc);
    }

    if (!fIndices.empty()) {
        CHECK_EQ(nPatches, fIndices.size());
        faceIndices = intBufferCache->LookupOrAdd(fIndices, alloc);
    }
}

std::string BilinearPatchMesh::ToString() const {
    std::string np = "(nullptr)";
    return StringPrintf(
        "[ BilinearMatchMesh reverseOrientation: %s transformSwapsHandedness: "
        "%s "
        "nPatches: %d nVertices: %d vertexIndices: %s p: %s n: %s "
        "uv: %s faceIndices: %s ]",
        reverseOrientation, transformSwapsHandedness, nPatches, nVertices,
        vertexIndices ? StringPrintf("%s", pstd::MakeSpan(vertexIndices, 4 * nPatches))
                      : np,
        p ? StringPrintf("%s", pstd::MakeSpan(p, nVertices)) : np,
        n ? StringPrintf("%s", pstd::MakeSpan(n, nVertices)) : np,
        uv ? StringPrintf("%s", pstd::MakeSpan(uv, nVertices)) : np,
        faceIndices ? StringPrintf("%s", pstd::MakeSpan(faceIndices, nPatches)) : np);
}

struct FaceCallbackContext {
    int face[4];
    std::vector<int> triIndices, quadIndices;
    // Vertex count of each face in file order (0 for skipped faces), used
    // to route face_indices values to triangles or quads.
    std::vector<uint8_t> faceKinds;
};

void rply_message_callback(p_ply ply, const char *message) {
    Warning("rply: %s", message);
}

/* Callback to handle vertex data from RPly */
int rply_vertex_callback(p_ply_argument argument) {
    Float *buffer;
    long index, flags;

    ply_get_argument_user_data(argument, (void **)&buffer, &flags);
    ply_get_argument_element(argument, nullptr, &index);

    int stride = (flags & 0x0F0) >> 4;
    int offset = flags & 0x00F;

    buffer[index * stride + offset] = (float)ply_get_argument_value(argument);

    return 1;
}

/* Callback to handle face data from RPly */
int rply_face_callback(p_ply_argument argument) {
    FaceCallbackContext *context;
    long flags;
    ply_get_argument_user_data(argument, (void **)&context, &flags);

    long length, value_index;
    ply_get_argument_property(argument, nullptr, &length, &value_index);

    if (value_index < 0) {
        // Called once per face with the list length before its values.
        if (length == 3 || length == 4)
            context->faceKinds.push_back(uint8_t(length));
        else {
            context->faceKinds.push_back(0);
            Warning("plymesh: Ignoring face with %i vertices (only triangles and quads "
                    "are supported!)",
                    (int)length);
        }
        return 1;
    } else if (length != 3 && length != 4)
        return 1;

    context->face[value_index] = (int)ply_get_argument_value(argument);

    if (value_index == length - 1) {
        if (length == 3)
            for (int i = 0; i < 3; ++i)
                context->triIndices.push_back(context->face[i]);
        else {
            CHECK_EQ(length, 4);

            // Note: modify order since we're specifying it as a blp...
            context->quadIndices.push_back(context->face[0]);
            context->quadIndices.push_back(context->face[1]);
            context->quadIndices.push_back(context->face[3]);
            context->quadIndices.push_back(context->face[2]);
        }
    }

    return 1;
}

int rply_faceindex_callback(p_ply_argument argument) {
    std::vector<int> *faceIndices;
    long flags;
    ply_get_argument_user_data(argument, (void **)&faceIndices, &flags);

    faceIndices->push_back((int)ply_get_argument_value(argument));

    return 1;
}

static bool TryReadPLYBinaryLE(const std::string &filename, TriQuadMesh &mesh) {
#if !(defined(__x86_64__) || defined(_M_X64) || defined(__aarch64__) || \
      (defined(__BYTE_ORDER__) && __BYTE_ORDER__ == __ORDER_LITTLE_ENDIAN__))
    return false;
#else
    FILE *f = std::fopen(filename.c_str(), "rb");
    if (!f)
        return false;
    struct FileCloser {
        FILE *fp;
        ~FileCloser() {
            if (fp)
                std::fclose(fp);
        }
    } closer{f};

    auto plyScalarSize = [](const char *t, bool *isFloat32, bool *isInt32,
                            bool *isUnsigned) -> int {
        *isFloat32 = false;
        *isInt32 = false;
        *isUnsigned = false;
        if (!std::strcmp(t, "char") || !std::strcmp(t, "int8"))
            return 1;
        if (!std::strcmp(t, "uchar") || !std::strcmp(t, "uint8")) {
            *isUnsigned = true;
            return 1;
        }
        if (!std::strcmp(t, "short") || !std::strcmp(t, "int16"))
            return 2;
        if (!std::strcmp(t, "ushort") || !std::strcmp(t, "uint16")) {
            *isUnsigned = true;
            return 2;
        }
        if (!std::strcmp(t, "int") || !std::strcmp(t, "int32")) {
            *isInt32 = true;
            return 4;
        }
        if (!std::strcmp(t, "uint") || !std::strcmp(t, "uint32")) {
            *isInt32 = true;
            *isUnsigned = true;
            return 4;
        }
        if (!std::strcmp(t, "float") || !std::strcmp(t, "float32")) {
            *isFloat32 = true;
            return 4;
        }
        if (!std::strcmp(t, "double") || !std::strcmp(t, "float64"))
            return 8;
        return 0;
    };

    char line[512];
    if (!std::fgets(line, sizeof(line), f))
        return false;
    size_t len0 = std::strlen(line);
    while (len0 > 0 && (line[len0 - 1] == '\n' || line[len0 - 1] == '\r'))
        line[--len0] = '\0';
    if (std::strcmp(line, "ply") != 0)
        return false;

    bool sawFormat = false;
    enum Section { None, Vertex, Face } section = None;
    bool sawVertex = false, sawFace = false;
    size_t vertexCount = 0, faceCount = 0;
    size_t vertexStride = 0;
    int offX = -1, offY = -1, offZ = -1;
    int offNX = -1, offNY = -1, offNZ = -1;
    // Track all 4 UV naming conventions with rply's exact priority
    int offUV[4][2] = {{-1, -1}, {-1, -1}, {-1, -1}, {-1, -1}};
    bool hasVertexIndices = false;
    int countSize = 0;
    bool countUnsigned = false;
    bool hasFaceIndices = false;
    bool sawEndHeader = false;

    for (int lineNum = 0; lineNum < 2048; ++lineNum) {
        if (!std::fgets(line, sizeof(line), f))
            return false;
        size_t l = std::strlen(line);
        if (l == sizeof(line) - 1 && line[l - 1] != '\n')
            return false;
        while (l > 0 && (line[l - 1] == '\n' || line[l - 1] == '\r'))
            line[--l] = '\0';

        char *tok[8];
        int nTok = 0;
        char *p = line;
        while (*p && nTok < 8) {
            while (*p == ' ' || *p == '\t')
                ++p;
            if (!*p)
                break;
            tok[nTok++] = p;
            while (*p && *p != ' ' && *p != '\t')
                ++p;
            if (*p)
                *p++ = '\0';
        }
        if (nTok == 0)
            continue;
        if (!std::strcmp(tok[0], "comment") || !std::strcmp(tok[0], "obj_info"))
            continue;
        if (!std::strcmp(tok[0], "end_header")) {
            sawEndHeader = true;
            break;
        }
        if (!std::strcmp(tok[0], "format")) {
            if (nTok != 3 || std::strcmp(tok[1], "binary_little_endian") != 0 ||
                std::strcmp(tok[2], "1.0") != 0)
                return false;
            sawFormat = true;
            continue;
        }
        if (!std::strcmp(tok[0], "element")) {
            if (nTok != 3)
                return false;
            char *ep = nullptr;
            unsigned long long cnt = std::strtoull(tok[2], &ep, 10);
            if (!ep || *ep != '\0')
                return false;
            if (!std::strcmp(tok[1], "vertex")) {
                if (sawVertex || sawFace)
                    return false;
                sawVertex = true;
                vertexCount = size_t(cnt);
                section = Vertex;
            } else if (!std::strcmp(tok[1], "face")) {
                if (!sawVertex || sawFace)
                    return false;
                sawFace = true;
                faceCount = size_t(cnt);
                section = Face;
            } else {
                return false;
            }
            continue;
        }
        if (!std::strcmp(tok[0], "property")) {
            if (section == Vertex) {
                if (nTok != 3)
                    return false;
                bool isF32 = false, isI32 = false, isU = false;
                int sz = plyScalarSize(tok[1], &isF32, &isI32, &isU);
                if (sz == 0)
                    return false;
                int off = int(vertexStride);
                const char *name = tok[2];
                if (!std::strcmp(name, "x")) {
                    if (!isF32) return false;
                    offX = off;
                } else if (!std::strcmp(name, "y")) {
                    if (!isF32) return false;
                    offY = off;
                } else if (!std::strcmp(name, "z")) {
                    if (!isF32) return false;
                    offZ = off;
                } else if (!std::strcmp(name, "nx")) {
                    if (!isF32) return false;
                    offNX = off;
                } else if (!std::strcmp(name, "ny")) {
                    if (!isF32) return false;
                    offNY = off;
                } else if (!std::strcmp(name, "nz")) {
                    if (!isF32) return false;
                    offNZ = off;
                } else if (!std::strcmp(name, "u")) {
                    if (!isF32) return false;
                    offUV[0][0] = off;
                } else if (!std::strcmp(name, "v")) {
                    if (!isF32) return false;
                    offUV[0][1] = off;
                } else if (!std::strcmp(name, "s")) {
                    if (!isF32) return false;
                    offUV[1][0] = off;
                } else if (!std::strcmp(name, "t")) {
                    if (!isF32) return false;
                    offUV[1][1] = off;
                } else if (!std::strcmp(name, "texture_u")) {
                    if (!isF32) return false;
                    offUV[2][0] = off;
                } else if (!std::strcmp(name, "texture_v")) {
                    if (!isF32) return false;
                    offUV[2][1] = off;
                } else if (!std::strcmp(name, "texture_s")) {
                    if (!isF32) return false;
                    offUV[3][0] = off;
                } else if (!std::strcmp(name, "texture_t")) {
                    if (!isF32) return false;
                    offUV[3][1] = off;
                }
                vertexStride += size_t(sz);
            } else if (section == Face) {
                if (nTok == 5 && !std::strcmp(tok[1], "list") &&
                    !std::strcmp(tok[4], "vertex_indices") && !hasVertexIndices) {
                    bool cF = false, cI = false, cU = false;
                    int cSz = plyScalarSize(tok[2], &cF, &cI, &cU);
                    if (cSz == 0 || cF || cSz > 4)
                        return false;
                    bool iF = false, iI = false, iU = false;
                    int iSz = plyScalarSize(tok[3], &iF, &iI, &iU);
                    if (!iI || iSz != 4)
                        return false;
                    hasVertexIndices = true;
                    countSize = cSz;
                    countUnsigned = cU;
                } else if (nTok == 3 && !std::strcmp(tok[2], "face_indices") &&
                           hasVertexIndices && !hasFaceIndices) {
                    bool fF = false, fI = false, fU = false;
                    int fSz = plyScalarSize(tok[1], &fF, &fI, &fU);
                    if (!fI || fSz != 4)
                        return false;
                    hasFaceIndices = true;
                } else {
                    return false;
                }
            } else {
                return false;
            }
            continue;
        }
        return false;
    }

    if (!sawEndHeader || !sawFormat || vertexCount == 0 || faceCount == 0 ||
        offX < 0 || offY < 0 || offZ < 0 || !hasVertexIndices)
        return false;

    bool hasN = (offNX >= 0 && offNY >= 0 && offNZ >= 0);
    int offU = -1, offV = -1;
    for (int k = 0; k < 4; ++k) {
        if (offUV[k][0] >= 0 && offUV[k][1] >= 0) {
            offU = offUV[k][0];
            offV = offUV[k][1];
            break;
        }
    }
    bool hasUV = (offU >= 0 && offV >= 0);

#if defined(PBRT_IS_WINDOWS)
    int64_t headerEnd = _ftelli64(f);
    if (headerEnd < 0 || _fseeki64(f, 0, SEEK_END) != 0)
        return false;
    int64_t fileSize = _ftelli64(f);
    if (fileSize < headerEnd || _fseeki64(f, headerEnd, SEEK_SET) != 0)
        return false;
#else
    off_t headerEnd = ftello(f);
    if (headerEnd < 0 || fseeko(f, 0, SEEK_END) != 0)
        return false;
    off_t fileSize = ftello(f);
    if (fileSize < headerEnd || fseeko(f, headerEnd, SEEK_SET) != 0)
        return false;
#endif

    size_t payloadBytes = size_t(fileSize - headerEnd);
    if (vertexCount > payloadBytes / vertexStride)
        return false;
    size_t vertexBytes = vertexCount * vertexStride;
    size_t faceBytes = payloadBytes - vertexBytes;

    // Bulk read & unpack vertices
    mesh.p.resize(vertexCount);
    if (hasN)
        mesh.n.resize(vertexCount);
    if (hasUV)
        mesh.uv.resize(vertexCount);

    if (sizeof(Float) == 4 && sizeof(Point3f) == 12 && vertexStride == 12 &&
        offX == 0 && offY == 4 && offZ == 8 && !hasN && !hasUV) {
        if (std::fread(mesh.p.data(), 1, vertexBytes, f) != vertexBytes) {
            mesh = TriQuadMesh();
            return false;
        }
    } else {
        std::vector<uint8_t> vbuf(vertexBytes);
        if (std::fread(vbuf.data(), 1, vertexBytes, f) != vertexBytes) {
            mesh = TriQuadMesh();
            return false;
        }
        const uint8_t *vp = vbuf.data();
        Point3f *pOut = mesh.p.data();
        Normal3f *nOut = hasN ? mesh.n.data() : nullptr;
        Point2f *uvOut = hasUV ? mesh.uv.data() : nullptr;
        auto unpackVerts = [&](int64_t start, int64_t end) {
            for (int64_t i = start; i < end; ++i) {
                const uint8_t *rec = vp + size_t(i) * vertexStride;
                float x, y, z;
                std::memcpy(&x, rec + offX, 4);
                std::memcpy(&y, rec + offY, 4);
                std::memcpy(&z, rec + offZ, 4);
                pOut[i] = Point3f(x, y, z);
                if (hasN) {
                    float nx, ny, nz;
                    std::memcpy(&nx, rec + offNX, 4);
                    std::memcpy(&ny, rec + offNY, 4);
                    std::memcpy(&nz, rec + offNZ, 4);
                    nOut[i] = Normal3f(nx, ny, nz);
                }
                if (hasUV) {
                    float u, v;
                    std::memcpy(&u, rec + offU, 4);
                    std::memcpy(&v, rec + offV, 4);
                    uvOut[i] = Point2f(u, v);
                }
            }
        };
        if (vertexCount >= 32768 && RunningThreads() > 1)
            ParallelFor(0, int64_t(vertexCount), unpackVerts);
        else
            unpackVerts(0, int64_t(vertexCount));
    }

    // Bulk read faces
    std::vector<uint8_t> fbuf(faceBytes);
    if (faceBytes > 0 && std::fread(fbuf.data(), 1, faceBytes, f) != faceBytes) {
        mesh = TriQuadMesh();
        return false;
    }

    // Fast parallel path for pure triangle meshes (countSize == 1, no face_indices, 13B/face)
    if (!hasFaceIndices && countSize == 1 && faceBytes == faceCount * 13) {
        mesh.triIndices.resize(faceCount * 3);
        const uint8_t *fp = fbuf.data();
        int *triOut = mesh.triIndices.data();
        std::atomic<bool> allTri{true};
        auto unpackTris = [&](int64_t start, int64_t end) {
            for (int64_t i = start; i < end; ++i) {
                const uint8_t *rec = fp + size_t(i) * 13;
                if (rec[0] != 3) {
                    allTri.store(false, std::memory_order_relaxed);
                    return;
                }
                int32_t v0, v1, v2;
                std::memcpy(&v0, rec + 1, 4);
                std::memcpy(&v1, rec + 5, 4);
                std::memcpy(&v2, rec + 9, 4);
                triOut[3 * i + 0] = v0;
                triOut[3 * i + 1] = v1;
                triOut[3 * i + 2] = v2;
            }
        };
        if (faceCount >= 32768 && RunningThreads() > 1)
            ParallelFor(0, int64_t(faceCount), unpackTris);
        else
            unpackTris(0, int64_t(faceCount));
        if (allTri.load(std::memory_order_relaxed))
            return true;
        mesh.triIndices.clear();
    }

    // General fast in-memory sequential face parser (triangles + quads + face_indices)
    mesh.triIndices.reserve(faceCount * 3);
    if (hasFaceIndices)
        mesh.triFaceIndices.reserve(faceCount);
    const uint8_t *cur = fbuf.data();
    const uint8_t *end = cur + fbuf.size();
    for (size_t fi = 0; fi < faceCount; ++fi) {
        if (cur + size_t(countSize) > end) {
            mesh = TriQuadMesh();
            return false;
        }
        int64_t len = 0;
        if (countSize == 1) {
            len = countUnsigned ? int64_t(cur[0]) : int64_t(int8_t(cur[0]));
        } else if (countSize == 2) {
            if (countUnsigned) {
                uint16_t v;
                std::memcpy(&v, cur, 2);
                len = int64_t(v);
            } else {
                int16_t v;
                std::memcpy(&v, cur, 2);
                len = int64_t(v);
            }
        } else {
            if (countUnsigned) {
                uint32_t v;
                std::memcpy(&v, cur, 4);
                len = int64_t(v);
            } else {
                int32_t v;
                std::memcpy(&v, cur, 4);
                len = int64_t(v);
            }
        }
        cur += size_t(countSize);
        if (len < 0 || size_t(len) > size_t(end - cur) / 4) {
            mesh = TriQuadMesh();
            return false;
        }
        if (len == 3) {
            int32_t v0, v1, v2;
            std::memcpy(&v0, cur, 4);
            std::memcpy(&v1, cur + 4, 4);
            std::memcpy(&v2, cur + 8, 4);
            mesh.triIndices.push_back(v0);
            mesh.triIndices.push_back(v1);
            mesh.triIndices.push_back(v2);
        } else if (len == 4) {
            int32_t v0, v1, v2, v3;
            std::memcpy(&v0, cur, 4);
            std::memcpy(&v1, cur + 4, 4);
            std::memcpy(&v2, cur + 8, 4);
            std::memcpy(&v3, cur + 12, 4);
            // Note: modify order since we're specifying it as a blp...
            mesh.quadIndices.push_back(v0);
            mesh.quadIndices.push_back(v1);
            mesh.quadIndices.push_back(v3);
            mesh.quadIndices.push_back(v2);
        } else {
            Warning("plymesh: Ignoring face with %i vertices (only triangles and quads "
                    "are supported!)",
                    int(len));
        }
        cur += size_t(len) * 4;
        if (hasFaceIndices) {
            if (cur + 4 > end) {
                mesh = TriQuadMesh();
                return false;
            }
            int32_t fidx;
            std::memcpy(&fidx, cur, 4);
            if (len == 3)
                mesh.triFaceIndices.push_back(fidx);
            else if (len == 4)
                mesh.quadFaceIndices.push_back(fidx);
            cur += 4;
        }
    }
    return true;
#endif
}

TriQuadMesh TriQuadMesh::ReadPLY(const std::string &filename) {
    TriQuadMesh mesh;

    if (!TryReadPLYBinaryLE(filename, mesh)) {
        p_ply ply = ply_open(filename.c_str(), rply_message_callback, 0, nullptr);
        if (!ply)
            ErrorExit("Couldn't open PLY file \"%s\"", filename);

        if (ply_read_header(ply) == 0)
            ErrorExit("Unable to read the header of PLY file \"%s\"", filename);

        p_ply_element element = nullptr;
        size_t vertexCount = 0, faceCount = 0;

        /* Inspect the structure of the PLY file */
        while ((element = ply_get_next_element(ply, element)) != nullptr) {
            const char *name;
            long nInstances;

            ply_get_element_info(element, &name, &nInstances);
            if (strcmp(name, "vertex") == 0)
                vertexCount = nInstances;
            else if (strcmp(name, "face") == 0)
                faceCount = nInstances;
        }

        if (vertexCount == 0 || faceCount == 0)
            ErrorExit("%s: PLY file is invalid! No face/vertex elements found!",
                      filename);

        mesh.p.resize(vertexCount);
        if (ply_set_read_cb(ply, "vertex", "x", rply_vertex_callback, mesh.p.data(),
                            0x30) == 0 ||
            ply_set_read_cb(ply, "vertex", "y", rply_vertex_callback, mesh.p.data(),
                            0x31) == 0 ||
            ply_set_read_cb(ply, "vertex", "z", rply_vertex_callback, mesh.p.data(),
                            0x32) == 0) {
            ErrorExit("%s: Vertex coordinate property not found!", filename);
        }

        mesh.n.resize(vertexCount);
        if (ply_set_read_cb(ply, "vertex", "nx", rply_vertex_callback, mesh.n.data(),
                            0x30) == 0 ||
            ply_set_read_cb(ply, "vertex", "ny", rply_vertex_callback, mesh.n.data(),
                            0x31) == 0 ||
            ply_set_read_cb(ply, "vertex", "nz", rply_vertex_callback, mesh.n.data(),
                            0x32) == 0)
            mesh.n.resize(0);

        /* There seem to be lots of different conventions regarding UV coordinate
         * names */
        mesh.uv.resize(vertexCount);
        if (((ply_set_read_cb(ply, "vertex", "u", rply_vertex_callback, mesh.uv.data(),
                              0x20) != 0) &&
             (ply_set_read_cb(ply, "vertex", "v", rply_vertex_callback, mesh.uv.data(),
                              0x21) != 0)) ||
            ((ply_set_read_cb(ply, "vertex", "s", rply_vertex_callback, mesh.uv.data(),
                              0x20) != 0) &&
             (ply_set_read_cb(ply, "vertex", "t", rply_vertex_callback, mesh.uv.data(),
                              0x21) != 0)) ||
            ((ply_set_read_cb(ply, "vertex", "texture_u", rply_vertex_callback,
                              mesh.uv.data(), 0x20) != 0) &&
             (ply_set_read_cb(ply, "vertex", "texture_v", rply_vertex_callback,
                              mesh.uv.data(), 0x21) != 0)) ||
            ((ply_set_read_cb(ply, "vertex", "texture_s", rply_vertex_callback,
                              mesh.uv.data(), 0x20) != 0) &&
             (ply_set_read_cb(ply, "vertex", "texture_t", rply_vertex_callback,
                              mesh.uv.data(), 0x21) != 0)))
            ;
        else
            mesh.uv.resize(0);

        FaceCallbackContext context;
        context.triIndices.reserve(faceCount * 3);
        context.quadIndices.reserve(faceCount * 4);
        if (ply_set_read_cb(ply, "face", "vertex_indices", rply_face_callback, &context,
                            0) == 0)
            ErrorExit("%s: vertex indices not found in PLY file", filename);

        std::vector<int> faceIndices;
        context.faceKinds.reserve(faceCount);
        if (ply_set_read_cb(ply, "face", "face_indices", rply_faceindex_callback,
                            &faceIndices, 0) != 0)
            faceIndices.reserve(faceCount);

        if (ply_read(ply) == 0)
            ErrorExit("%s: unable to read the contents of PLY file", filename);

        mesh.triIndices = std::move(context.triIndices);
        mesh.quadIndices = std::move(context.quadIndices);

        ply_close(ply);

        // Split the face indices between triangles and quads, dropping those
        // of faces that were skipped.
        if (!faceIndices.empty()) {
            if (faceIndices.size() != context.faceKinds.size())
                Warning("%s: number of face indices %d doesn't match number of faces %d. "
                        "Discarding face indices.",
                        filename, int(faceIndices.size()), int(context.faceKinds.size()));
            else {
                for (size_t i = 0; i < faceIndices.size(); ++i) {
                    if (context.faceKinds[i] == 3)
                        mesh.triFaceIndices.push_back(faceIndices[i]);
                    else if (context.faceKinds[i] == 4)
                        mesh.quadFaceIndices.push_back(faceIndices[i]);
                }
            }
        }
    }

    auto validateIndices = [&](const std::vector<int> &indices) {
        const size_t nv = mesh.p.size();
        if (indices.size() >= 65536 && RunningThreads() > 1) {
            std::atomic<bool> bad{false};
            const int *data = indices.data();
            ParallelFor(0, int64_t(indices.size()), [&](int64_t s, int64_t e) {
                for (int64_t i = s; i < e; ++i) {
                    int idx = data[i];
                    if (idx < 0 || size_t(idx) >= nv) {
                        bad.store(true, std::memory_order_relaxed);
                        return;
                    }
                }
            });
            if (!bad.load(std::memory_order_relaxed))
                return;
        }
        for (int idx : indices)
            if (idx < 0 || size_t(idx) >= nv)
                ErrorExit("plymesh: Vertex index %i is out of bounds! "
                          "Valid range is [0..%i)",
                          idx, int(nv));
    };
    validateIndices(mesh.triIndices);
    validateIndices(mesh.quadIndices);

    return mesh;
}

void TriQuadMesh::ConvertToOnlyTriangles() {
    if (quadIndices.empty())
        return;

    triIndices.reserve(triIndices.size() + 3 * quadIndices.size() / 2);

    for (size_t i = 0; i < quadIndices.size(); i += 4) {
        triIndices.push_back(quadIndices[i]);  // 0, 1, 2 of original
        triIndices.push_back(quadIndices[i + 1]);
        triIndices.push_back(quadIndices[i + 3]);

        triIndices.push_back(quadIndices[i]);  // 0, 2, 3 of original
        triIndices.push_back(quadIndices[i + 3]);
        triIndices.push_back(quadIndices[i + 2]);
    }

    // Both triangles from a quad get the quad's face index.
    for (int fi : quadFaceIndices) {
        triFaceIndices.push_back(fi);
        triFaceIndices.push_back(fi);
    }

    quadIndices.clear();
    quadFaceIndices.clear();
}

void TriQuadMesh::ComputeNormals() {
    CHECK_EQ(0, quadIndices.size());  // TODO: handle this...
    size_t nv = p.size();
    size_t nTris = triIndices.size() / 3;
#ifndef PBRT_CONSERVATIVE_FP
    if (nTris >= 16384 && RunningThreads() > 1) {
        using AtomicCoord =
            std::conditional_t<sizeof(Float) == sizeof(float), AtomicFloat, AtomicDouble>;
        n.resize(nv);
        const int *idx = triIndices.data();
        const Point3f *pts = p.data();
        Normal3f *norms = n.data();
        AtomicCoord *accum =
            static_cast<AtomicCoord *>(::operator new[](sizeof(AtomicCoord) * 3 * nv));
        ParallelFor(0, int64_t(nv), [accum](int64_t start, int64_t end) {
            for (int64_t i = start; i < end; ++i) {
                ::new (static_cast<void *>(&accum[3 * i + 0])) AtomicCoord(0);
                ::new (static_cast<void *>(&accum[3 * i + 1])) AtomicCoord(0);
                ::new (static_cast<void *>(&accum[3 * i + 2])) AtomicCoord(0);
            }
        });
        ParallelFor(0, int64_t(nTris), [idx, pts, accum](int64_t start, int64_t end) {
            for (int64_t t = start; t < end; ++t) {
                int v0 = idx[3 * t], v1 = idx[3 * t + 1], v2 = idx[3 * t + 2];
                Vector3f v10 = pts[v1] - pts[v0];
                Vector3f v21 = pts[v2] - pts[v1];
                Normal3f vn(Cross(v10, v21));
                Float l2 = LengthSquared(vn);
                if (l2 > 0) {
                    vn *= Float(1) / std::sqrt(l2);
                    accum[3 * size_t(v0) + 0].Add(vn.x);
                    accum[3 * size_t(v0) + 1].Add(vn.y);
                    accum[3 * size_t(v0) + 2].Add(vn.z);
                    accum[3 * size_t(v1) + 0].Add(vn.x);
                    accum[3 * size_t(v1) + 1].Add(vn.y);
                    accum[3 * size_t(v1) + 2].Add(vn.z);
                    accum[3 * size_t(v2) + 0].Add(vn.x);
                    accum[3 * size_t(v2) + 1].Add(vn.y);
                    accum[3 * size_t(v2) + 2].Add(vn.z);
                }
            }
        });
        ParallelFor(0, int64_t(nv), [accum, norms](int64_t start, int64_t end) {
            for (int64_t i = start; i < end; ++i) {
                Normal3f nn{Float(accum[3 * size_t(i) + 0]),
                            Float(accum[3 * size_t(i) + 1]),
                            Float(accum[3 * size_t(i) + 2])};
                Float l2 = LengthSquared(nn);
                if (l2 > 0)
                    nn *= Float(1) / std::sqrt(l2);
                norms[i] = nn;
            }
        });
        ::operator delete[](accum);
        return;
    }
#endif
    n.assign(nv, Normal3f(0, 0, 0));
    for (size_t i = 0; i < triIndices.size(); i += 3) {
        int v[3] = {triIndices[i], triIndices[i + 1], triIndices[i + 2]};
        Vector3f v10 = p[v[1]] - p[v[0]];
        Vector3f v21 = p[v[2]] - p[v[1]];

        Normal3f vn(Cross(v10, v21));
        Float l2 = LengthSquared(vn);
        if (l2 > 0) {
            vn *= Float(1) / std::sqrt(l2);
            n[v[0]] += vn;
            n[v[1]] += vn;
            n[v[2]] += vn;
        }
    }

    for (size_t i = 0; i < n.size(); ++i) {
        Float l2 = LengthSquared(n[i]);
        if (l2 > 0)
            n[i] *= Float(1) / std::sqrt(l2);
    }
}

std::string TriQuadMesh::ToString() const {
    return StringPrintf("[ TriQuadMesh p: %s n: %s uv: %s triIndices: %s "
                        "quadIndices: %s triFaceIndices: %s quadFaceIndices: %s ]",
                        p, n, uv, triIndices, quadIndices, triFaceIndices,
                        quadFaceIndices);
}

}  // namespace pbrt
