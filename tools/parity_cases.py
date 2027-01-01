"""Small, asset-free CPU regression inputs for docs/V4_PARITY_TESTS.md.

Case names are stable keys for historical results, not filenames to load.
Generate each pair from a common parent, changing just the requested control.
"""

from typing import NamedTuple

from check_transport_cli import SCENE


class Case(NamedTuple):
    text: str
    seed: int = 0


# A symmetric biconvex singlet and a 16 mm stop. Distances are in millimeters.
LENS = '''50 5 1.5 20
-50 2 1 20
0 45 0 16
'''
SOBOL = '"sobol" "integer pixelsamples" 8'
FIXED = SOBOL + ' "integer seed" 11'
DIFFUSE = 'Material "diffuse" "rgb reflectance" [0.42 0.42 0.42]'
INFINITE = 'LightSource "infinite" "rgb L" [0.14 0.18 0.24]'
TWO = '''LightSource "point" "point3 from" [1 3 -2] "rgb I" [5 4 3]
LightSource "point" "point3 from" [-1 3 -1] "rgb I" [35 25 20]'''
THREE = 'LightSource "point" "point3 from" [0 3 0] "rgb I" [1 2 1]\n' + TWO
COATING = {
    'cc': ('Material "coatedconductor" "float interface.eta" 1.5 "spectrum conductor.eta" "metal-Ag-eta" '
           '"spectrum conductor.k" "metal-Ag-k" "float conductor.roughness" 0.24 '
           '"float interface.roughness" 0.16'),
    'cd': 'Material "coateddiffuse" "rgb reflectance" [0.65 0.4 0.14] "float roughness" 0.16',
}
SPHERE = '''Film "rgb" "bool savefp16" false "integer xresolution" 24 "integer yresolution" 16
LookAt 3 -0.000002 0   0 -0.000002 0   0 0 1
Camera "perspective" "float fov" 0.00002
Sampler "sobol" "integer pixelsamples" 4
Integrator "path" "integer maxdepth" 0
WorldBegin
AreaLightSource "diffuse" "rgb L" [1 1 1]
Shape "sphere" "float radius" 1 "float phimax" {phi}
'''


def room(material=DIFFUSE, sampler=SOBOL, integrator='path', options='', lights=INFINITE):
    base = SCENE.split('{material}')[0].format(material='', sampler=sampler,
                                               integrator=integrator, options=options)
    base = base.replace('6 \nWorldBegin', '6\nWorldBegin').replace(INFINITE, lights)
    return base + f'''AttributeBegin
    {material}
    Translate 0.5 0.8 0.3
    Shape "sphere" "float radius" 0.8
AttributeEnd
'''


def nested(kind, depth):
    if kind == 'mat':
        lines = ['MakeNamedMaterial "m0" "string type" "diffuse" "rgb reflectance" [0.42 0.42 0.42]',
                 'MakeNamedMaterial "dark" "string type" "diffuse" "rgb reflectance" [0.03 0.03 0.03]']
        for i in range(1, depth + 1):
            lines.append(f'MakeNamedMaterial "m{i}" "string type" "mix" '
                         f'"string materials" ["m{i-1}" "dark"] "float amount" 0')
        material = f'NamedMaterial "m{depth}"'
    else:
        mix = kind == 'mix'
        prefix, color = ('k', '0.42 0.42 0.42') if mix else ('t', '0.1 0.22 0.44')
        lines = [f'Texture "{prefix}0" "spectrum" "constant" "rgb value" [{color}]']
        for i in range(1, depth + 1):
            control = (f'"texture tex1" "k{i-1}" "rgb tex2" [0.0 0.0 0.0] "float amount" 0' if mix
                       else f'"texture tex" "t{i-1}" "float scale" 1')
            lines.append(f'Texture "{prefix}{i}" "spectrum" "{kind}" {control}')
        material = f'Material "diffuse" "texture reflectance" "{prefix}{depth}"'
    return room(material).replace('WorldBegin', 'WorldBegin\n' + '\n'.join(lines) + '\n')


def audit_cases():
    scenes = {}
    contrasts = {}

    def add(name, text, seed=0):
        if name in scenes:
            raise ValueError(f'duplicate scene: {name}')
        scenes[name] = Case(text, seed)

    def compare(a, b, changed):
        if (a, b) in contrasts or scenes[a] == scenes[b]:
            raise ValueError(f'invalid control: {a} vs {b}')
        contrasts[a, b] = changed

    for key, desc in COATING.items():
        material = desc + ' "rgb albedo" [0.82 0.8 0.7]'
        thickness = ' "float thickness" 0.6'
        for tag, opt in [('', ''), ('g', ' "float g" 0.8'), ('ns', ' "integer nsamples" 4'),
                         ('md', ' "integer maxdepth" 1'), ('seed', ' ')]:
            add(key + tag, room(material + thickness + opt, FIXED), 7 if tag == 'seed' else 0)
            if tag:
                compare(key, key + tag, True)
        for kind in ('path', 'volpath'):
            for tag in ('0.01', '0.6', 'tx'):
                param = ' "texture thickness" "v"' if tag == 'tx' else f' "float thickness" {tag}'
                text = room(material + param, FIXED, kind)
                add(key + kind + tag, text.replace('WorldBegin', 'WorldBegin\nTexture "v" "float" '
                                                   '"constant" "float value" 0.6'))
            compare(key + kind + '0.01', key + kind + 'tx', True)
            compare(key + kind + '0.6', key + kind + 'tx', False)
    add('f0', room(sampler=FIXED))
    add('f7', room(sampler=FIXED), 7)
    compare('f0', 'f7', False)

    for n in ('', '4', '16'):
        add('ind' + n, room(sampler='"independent"' + (f' "integer pixelsamples" {n}' if n else '')))
    compare('ind', 'ind4', False)
    compare('ind', 'ind16', True)
    for tag, n in [('2', 2), ('4', 4), ('J', 4)]:
        spec = f'"stratified" "integer xsamples" {n} "integer ysamples" {n}'
        add('strat' + tag, room(sampler=spec + (' "bool jitter" false' if tag == 'J' else '')))
    compare('strat2', 'strat4', True)
    compare('strat4', 'stratJ', True)
    for name in ('halton', 'sobol', 'zsobol', 'paddedsobol'):
        spec = f'"{name}" "integer pixelsamples" 8'
        add(name, room(sampler=spec))
        add(name + 'none', room(sampler=spec + ' "string randomization" "none"'))
        compare(name, name + 'none', True)
    add('samauto', room().replace('Sampler ' + SOBOL, ''))
    for tag, name in zip('abc', ('zsobol', 'halton', 'sobol')):
        add('sam' + tag, room(sampler=f'"{name}" "integer pixelsamples" 16'))
        compare('samauto', 'sam' + tag, tag != 'a')

    for kind in ('path', 'volpath', 'bdpt', 'mlt'):
        opt = ' "integer chains" 8 "integer mutationsperpixel" 48 "integer bootstrapsamples" 512'
        text = room('Material "conductor" "float roughness" 0.004', integrator=kind)
        if kind == 'mlt':
            text = text.replace('"mlt"', '"mlt"' + opt)
        add(kind, text)
        add(kind + 'reg', text.replace('"integer maxdepth" 6', '"integer maxdepth" 6 "bool regularize" true'))
        compare(kind, kind + 'reg', True)
    for kind in ('path', 'volpath'):
        add('sss' + kind, room('Material "subsurface" "float scale" 1.0 "string name" "Skin1"', integrator=kind))
        add('glass' + kind, room('Material "dielectric" "float eta" 1.33', integrator=kind))
        for name, scale in [('a', 1), ('b', 15)]:
            sub = (f'Material "subsurface" "float scale" {scale} "rgb reflectance" [0.6 0.5 0.4] '
                   '"rgb mfp" [0.7 0.32 0.15]')
            add('tab' + kind + name, room(sub, integrator=kind))
        compare('tab' + kind + 'a', 'tab' + kind + 'b', kind == 'volpath')
        for prefix, lights in [('', INFINITE), ('two', TWO), ('ex', THREE)]:
            for mode in (('bvh', 'exhaustive') if prefix == 'ex' else ('bvh', 'power', 'uniform')):
                name = prefix + kind
                text = room(integrator=kind, lights=lights)
                add(name + mode, text.replace(f'"{kind}"', f'"{kind}" "string lightsampler" "{mode}"'))
                if mode != 'bvh':
                    compare(name + 'bvh', name + mode, True)
        text = room(integrator=kind)
        add(kind + 'def', text)
        for tag in ('pixel', 'wave'):
            opt = 'disablepixeljitter' if tag == 'pixel' else 'disablewavelengthjitter'
            add(kind + tag, f'Option "{opt}" true\n' + text)
            compare(kind + 'def', kind + tag, True)
        for seed in (7, 1):
            add('f' + kind + ('1' if seed == 1 else ''), room(sampler=SOBOL + ' "integer seed" 1',
                                                           integrator=kind), seed)
        compare('f' + kind, 'f' + kind + '1', False)
    for kind, opts in [('simplepath', [('lights', '"bool samplelights" false'), ('bsdf', '"bool samplebsdf" false')]),
                       ('ambientocclusion', [('cos', '"bool cossample" false'), ('cut', '"float maxdistance" 0.03')])]:
        base = room(integrator=kind)
        if kind == 'ambientocclusion':
            base = base.replace('"integer maxdepth" 6', '')
        add(kind + 'def', base)
        for tag, opt in opts:
            text = (base.replace('WorldBegin', opt + '\nWorldBegin') if kind == 'ambientocclusion'
                    else base.replace('"integer maxdepth" 6', opt))
            add(kind + tag, text)
            compare(kind + 'def', kind + tag, True)

    for name, depths in [('mat', (1, 8, 9, 32, 33)), ('scale', (1, 3, 9)), ('mix', (1, 7, 8, 9, 10, 12))]:
        for n in depths:
            add(name + str(n), nested(name, n))
            if n != 1:
                compare(name + '1', name + str(n), False)
    for key, phi in [('full', 360), ('wide', 359.9997), ('cut', 359.9)]:
        add('phi' + key, SPHERE.format(phi=phi))
    compare('phifull', 'phiwide', True)
    compare('phifull', 'phicut', True)
    compare('phicut', 'phiwide', False)
    for n in (32, 33):
        add('wide' + str(n), room().replace('LookAt', f'PixelFilter "gaussian" "float xradius" {n} '
                                            f'"float yradius" {n} "float sigma" 3\nLookAt'))

    power = room(sampler='"sobol" "integer pixelsamples" 16',
                 lights='LightSource "point" "point3 from" [1 3 -2] "rgb I" [0.000001 0.000001 0.000001]')
    power = power[:power.index('AttributeBegin')] + power[power.index('AttributeEnd') + len('AttributeEnd'):]
    power = power.replace('"path"', '"path" "string lightsampler" "power"')
    for i in range(1, 5):
        name = 'weak' + str(i)
        add(name, power, i)
        add(name + 'z', power.replace('WorldBegin', 'WorldBegin\nLightSource "point" '
                                      '"point3 from" [-1 3 1] "rgb I" [0 0 0]'), i)
        compare(name, name + 'z', False)
    for i in range(1, 4):
        add('sobol' + str(i), scenes['sobol'].text, i)
        add('soboln' + str(i), scenes['sobolnone'].text, i)
        compare('sobol' + str(i), 'soboln' + str(i), True)
        prefix = f'repeat{i}'
        for name in ('cc', 'cd', 'mix9', 'mix1', 'pathreg', 'bdptreg', 'path', 'bdpt', 'tabpatha', 'tabpathb'):
            add(prefix + name, scenes[name].text, i)
        for a, b in [('mix1', 'mix9'), ('path', 'pathreg'), ('bdpt', 'bdptreg'), ('tabpatha', 'tabpathb')]:
            compare(prefix + a, prefix + b, contrasts[a, b])
    photons = room(sampler='"sobol" "integer pixelsamples" 64', integrator='sppm', lights='')
    photons = photons.replace('"integer maxdepth" 6', '"integer maxdepth" 4 "integer photonsperiteration" 1536')
    for i in range(4):
        add('sppm' + str(i), photons[:photons.rindex('AttributeBegin')], i)
    return scenes, contrasts
