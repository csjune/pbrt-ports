// Report the native pbrt-v4 sphere interaction for the oblique-hit regression.
// Compile with src/pbrt/util/transform.cpp from the same checkout.
#include <pbrt/pbrt.h>

#include <pbrt/interaction.h>
#include <pbrt/shapes.h>
#include <pbrt/util/float.h>
#include <pbrt/util/transform.h>

#include <cmath>
#include <cstdio>

using namespace pbrt;

static void Print(const char *label, Float x, Float y, Float z) {
    std::printf("%s %.17g %.17g %.17g | %llx %llx %llx\n", label,
                double(x), double(y), double(z),
                static_cast<unsigned long long>(FloatToBits(x)),
                static_cast<unsigned long long>(FloatToBits(y)),
                static_cast<unsigned long long>(FloatToBits(z)));
}

static int CheckSphere(Float radius) {
    Transform t = Translate(Vector3f(.5f, -.8f, 5.3f)), inv = Inverse(t);
    Sphere sphere(&t, &inv, false, radius, -radius, radius, 360);
    Ray ray(Point3f(0, 0, 0), Vector3f(.023327226f, -.019546723f, .99953675f));
    auto hit = sphere.BasicIntersect(ray, 100);
    if (!hit) return 1;
    auto si = sphere.InteractionFromIntersection(*hit, -ray.d, 0);
    std::printf("FP%zu t %.17g\n", sizeof(Float) * 8, double(hit->tHit));
    Print("pObj", hit->pObj.x, hit->pObj.y, hit->pObj.z);
    Print("dpdu", si.dpdu.x, si.dpdu.y, si.dpdu.z);
    Print("dpdv", si.dpdv.x, si.dpdv.y, si.dpdv.z);
    auto cross = Cross(si.dpdu, si.dpdv);
    Print("cross", cross.x, cross.y, cross.z);
    auto n = Normalize(cross);
    Print("object normal", n.x, n.y, n.z);
    Print("shading normal", si.shading.n.x, si.shading.n.y, si.shading.n.z);
    return std::isfinite(LengthSquared(si.shading.n)) ? 0 : 1;
}

int main() {
    // Include both a literal and a run-time input to distinguish compile-time
    // folding from the target libm used by cameras and scene geometry.
    volatile Float radius = .8f;
    Float r = radius;
    Print("angles", std::acos(-r / r), std::acos(r / r), Radians(Float(360)));
    std::puts("constant radius");
    if (CheckSphere(.8f)) return 1;
    std::puts("runtime radius");
    return CheckSphere(r);
}
