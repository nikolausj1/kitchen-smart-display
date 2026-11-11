---
title: "Aquarium - KSK Bass Aquarium Technical Digest"
created: 2026-11-11
modified: 2026-11-11
version: 1.0
author: Claude Sonnet 5 (claude-sonnet-5)
tags: [design, reference, aquarium, scenekit, three-js, port-notes]
---

# KSK Bass Aquarium: Technical Digest for the SceneKit Port

Source: `art-src/aquarium/reference/ksk-bass-aquarium.html` (9172 lines, one `<script type="module">` from line 415 to 9171, Three.js 0.160.0 from jsDelivr, plus addons EffectComposer, RenderPass, GTAOPass, BokehPass, UnrealBloomPass, ShaderPass, OutputPass, BufferGeometryUtils, OrbitControls). The author gave permission to adapt it. Companion design: `aquarium.md`.

All line numbers below refer to the source file. All distances in the source are metres, y is up, the tank is centred on x and z with the sand near y = 0. Fish are built in "body units" (total length = 1) and scaled by `lengthM`.

What is NOT covered in depth because it is irrelevant to a native tropical tank: the synthesized WebAudio ambience and lo-fi music (531-886), the HUD/CSS (9-267), the stream director camera (6624-7092), chat commands, bets, leaderboards, replay, QR card, facts (7347-8220). They are skipped on purpose. Everything that affects pictures, motion or behaviour is covered.

## 0. File map (line ranges)

| Lines | Content |
|---|---|
| 9-267 | CSS for HUD and panel |
| 271-406 | HTML: canvas, HUD chips, tuning panel, overlays |
| 416-440 | imports and two `ShaderChunk` patches (shadow floor, NaN guard) |
| 446-516 | `SPECIES`, `PREY`, `DEFAULTS` |
| 518-529 | URL parameters, QUALITY, STREAM |
| 531-886 | sound (skipped) |
| 888-938 | math helpers, `monotoneCurve`, noise, body outline `shapeFns`, `sectionPoint` |
| 941-1053 | renderer, scene, fog, environment map, camera, tank constants, sand height function, lights |
| 1055-1137 | caustics GLSL and `withCaustics` material injector |
| 1139-1290 | sand mesh and grain texture, back wall texture |
| 1291-1334 | glass, silicone, LED lamp |
| 1335-1438 | water surface shader and the mirror render target |
| 1440-1563 | light shaft cards, floating motes, kicked-up sand sediment |
| 1565-1628 | seeded RNG, 3D noise, obstacle lists and push functions |
| 1630-1750 | driftwood |
| 1752-1919 | rocks, contact shadows, gravel and grit |
| 1921-2438 | plants (shader, eelgrass, sword, ludwigia, fern, moss, sagittaria, hornwort, leaves, twigs), bass holding spots |
| 2444-2618 | fish root, `paintBody` (skin texture) |
| 2620-2725 | backlit fin patch, `finTexture`, fin grid helpers, skin material |
| 2727-3137 | `buildFish` (body, mouth interior, tongue, gill arches, gill covers, gills, fins, eyes) |
| 3139-3176 | sand contact darkening |
| 3178-3329 | swim wave, mouth/gill timing, `updateFish` (vertex deformation) |
| 3331-3784 | bass behaviour: state setters, senses, prey picking, `think` |
| 3786-3849 | two bass, growth, `useBass`, dynamic obstacle capsules |
| 3851-4049 | school/prey globals, scale flakes, `SMALL_FISH.shad`, bluegill |
| 4050-4440 | other small fish species and the catfish and gar shapes |
| 4442-4642 | `taperTube`, `smallFishKit` (generic small-fish builder), `makePrey` |
| 4644-4738 | dropping the school, resident sunfish, adopt |
| 4739-5253 | glass shrimp and crayfish (`BENTHOS`) |
| 5255-5560 | lure (angler game, skipped in detail) |
| 5562-5757 | catfish and gar visitors |
| 5760-6040 | `updateSchool` (boids, flee, flash) and `poseSmall` (small-fish bend) |
| 6042-6147 | camera presets, UI |
| 6157-6409 | snails, mussels, bubbles |
| 6411-6622 | post-processing chain, dynamic resolution, resize |
| 7116-7345 | time of day keys, sun, moon, storm, weather |
| 8186-8355 | floating plants, airstone bubbles |
| 8356-8640 | surface life (striders, bug, flowers, cloud shadows) |
| 8635-8876 | turtle |
| 8877-8915 | `PUSH`: big-body record for plants |
| 8916-9170 | `simStep`, `stepBass`, PIP, `frame()` main loop |

## 1. Overall structure

### 1.1 Main loop (lines 8932-9170)

`requestAnimationFrame(frame)`. `frame()` asks for the next frame first so that an exception skips only one frame.

```js
const realDt = Math.min(clock.getDelta(), 0.05);
const dt = paused || replay.active ? 0 : realDt * rate * (reduceMotion ? 0.5 : 1);
simT += dt;
```

There is no fixed timestep: a single variable `dt` clamped to 50 ms. `simT` (seconds, scaled by the playback `rate` 1, 0.5, 0.25, 0.1) is the one clock for all procedural animation and is fed to shaders as `U.uTime.value = simT`.

Order inside one frame:

1. `simStep(dt)`: for each bass `useBass(b); setDyn(b); stepBass(dt, think(dt))` (brain then body), then `updateCat`, `updateGar`, turtle, `BENTHOS.update` (shrimp, crayfish), snails, mussels, bubbles, drifting leaf, litter, `updateSchool`, lure, scale flakes, surface life.
2. `sfx.update`, camera follow.
3. `updateStorm`, `updateDay` (lights, fog colour, caustic strength, wall brightness etc.), `updateNightSpot`.
4. `U.uTime = simT`; light shaft cards oriented and faded; sand kicked up by fast tails near the floor; `updateSediment`; `FLOAT.update` (floating plants, airstone bubbles); drifting motes advanced on the CPU with current plus bass wake.
5. `PUSH.update` (record of big bodies for the plant shader).
6. Fog density scaled by the share of the view that is inside water (`FOG * clamp(tOut/dist, 0.25, 1)`, lines 9138-9150).
7. Render: if `cinematic`: set DOF focus to the star fish's head, `MIRROR.update`, `updateTrail`, `VOLUME.update`, `composer.render()`. Else `renderer.render`.

Pose cost control: `stepBass` only calls `updateFish` (the CPU vertex bending) every frame when the camera is within 0.5 m of the fish, every 2nd frame when 0.5 to 0.85 m, every 3rd beyond 0.85 m (lines 8997-8999). Strikes always pose every frame.

### 1.2 Scene graph

```
scene (background #081011, FogExp2(WATER, 0.8), environment = PMREM of a small procedural scene)
 sun DirectionalLight (shadow) , hemi HemisphereLight, rim DirectionalLight, flashLight (lightning), nightSpots (3 SpotLights)
 tank Group
   sand mesh + sand cut-faces (front, 2 ends)
   back wall plane (painted canvas), 2 end-wall planes (same texture, offset)
   glass panes (front, 2 ends), corner edge bars, silicone cylinders, waterline strips, base box, LED lamp group
   surface (ShaderMaterial plane)
   water Group: 22 light-shaft cards, 520 motes (Points), 320 sediment (Points)
   driftwood branches (one mesh each), rocks, contact decals, gravel instanced (4 shapes x up to 170), grit instanced (2600)
   plants: one merged mesh per plant type (EEL, SWORD, LUD, FERN, MOSS, SAG, HORN), fallen leaves instanced, twigs
   snails x4, mussels x3, bubbles instanced (90), floating plant rosettes x7, airstone and 90 instanced bubbles
 for each bass: root Group (rotation order 'YZX') -> inner Group (rotation.y = PI, scale = lengthM, position.x = 0.4*lengthM) -> body, mouth interior, tongue, 4 gill arches, 2 gill covers, 2 gill lining, 2 gill filament meshes, 8 fin meshes, eyes
 each small fish: Group with body mesh, fin meshes, 2 eyes (and barbels)
 FLAKES instanced mesh, rain LineSegments
```

### 1.3 Time and randomness

* Behaviour and ambient motion use unseeded `Math.random()` (re-rolls every load). Scene layout and textures are deterministic: `rng(seed)` is mulberry32 (line 1569): `seed |= 0; seed = seed + 0x6D2B79F5 | 0; t = Math.imul(seed ^ seed >>> 15, 1 | seed); t = t + Math.imul(t ^ t >>> 7, 61 | t) ^ t; return ((t ^ t >>> 14) >>> 0) / 4294967296`. Seeds used: 20261019 (environment), 4711 (back wall), 77 (shafts), 5150 (gravel, floating plants, valley), 9091 (foreground plants), 3131 (moss), 8086 (surface), 7272 (mussels), 4321 (burrow).
* Textures use the deterministic hash noise `hash2(x,y)` (integer hash), `vnoise`, `fbm(x, y, octaves=3)` with value noise using smoothstep interpolation (lines 909-920), and 3D versions `hash3`, `vnoise3`, `fbm3(…, o=4)` (1570-1581).
* `clamp(v,a,b)`, `lerp`, `smooth(a,b,x)` = Hermite smoothstep (line 890). `smooth(a,b,x)` is used everywhere as a soft mask, including with reversed edges (`smooth(0.28, 0.0, x)`).

### 1.4 Quality settings (line 526 and uses)

`?quality=low|medium|high|ultra`. Default `high` on a page, `medium` when `?stream=1`.

| Setting | low | medium | high | ultra |
|---|---|---|---|---|
| Sun shadow map size (1047) | 1024 | 1024 | 2048 | 4096 |
| Mirror render target for surface reflection | off | on | on | on |
| GTAO ambient occlusion | off | 8 samples, denoise radius 4 | 16 samples, radius 6 | same as high |
| Cinematic composer (AO, DOF, bloom, grade) | off | on | on | on |
| Volumetric light-shaft pass steps (off by default, `?shafts=1`) | off | 14 | 22 | 28 |
| Pixel ratio (6610) | 1 | 1 | adaptive 1 to min(dpr,2) (1.5 cap when cinematic and not adaptive) | max(1.5, min(dpr,2)) |
| Motion blur trail on strikes | off | on | on | on |

Adaptive resolution (6593-6606): measured over 3 s windows; if fps < 40 and ratio > 1 drop 0.25; if fps > 55 and ratio < max and 30 s since last drop, raise 0.25. Streams use a fixed resolution.

Camera: `PerspectiveCamera(35, aspect, 0.01, 20)`, tall frames (aspect < 0.9) widen fov to keep about 40 degrees horizontal: `min(72, 2*atan(tan(20deg)/aspect))`. Initial camera `(0, 0.21, 1.15)` target `(0, 0.2, 0)`. Camera presets (6045-6054): tank pos `[0,0.21,1.42]`, side offset `[0.02,0.03,0.5]`, top `[0,0.5,0.001]`, front `[0.48,0.02,0]`, diag `[0.32,0.13,0.36]`, head `[0.21,0.03,0.25]`, headSide `[0,0.015,0.3]`, mouthIn `[0.17,-0.005,0.07]`.

### 1.5 Tuning panel (lines 297-392, 6098-6147)

Sliders (id, range, step 0.01, default `DEFAULTS` line 516 = `{ hs:1, ws:1, mouth:1, ped:1, dark:0.62, stripe:0.8, speed:1, amp:1, wave:1 }`):

| Param | Label | Range | Effect |
|---|---|---|---|
| hs | Body depth | 0.8 to 1.2 | multiplies top and bottom profile, rebuilds mesh |
| ws | Body width | 0.8 to 1.3 | multiplies width profile, rebuilds mesh |
| mouth | Mouth size | 0.8 to 1.25 | mouth corner x, jaw angle, protrusion |
| ped | Tail base thickness | 0.7 to 1.3 | lerp(1, ped, smooth(0.72, 0.92, u)) on profile |
| dark | Body darkness | 0 to 1 | colour multipliers in `paintBody` (repaint, 140 ms debounce) |
| stripe | Lateral stripe | 0 to 1 | pattern strength (repaint) |
| speed | Swim speed | 0.5 to 2 | multiplies cruise/burst/stalk speeds |
| amp | Tail beat amplitude | 0.5 to 1.6 | multiplies `swim.amp` |
| wave | Body wavelength | 0.7 to 1.4 | multiplies wavelength in `lateral()` |

Per species `tune` overrides: smallmouth `{ dark: 0.5, stripe: 0.85 }`. Other controls: playback rate 1, 0.5, 0.25, 0.1; swim mode (roam or swim in place); time of day (clock, 6.2 dawn, 12 day, 18.2 dusk, 23 night); thunderstorm button; camera preset; follow checkbox; star fish; mouth mode (breathe, closed, open wide); strike, drop baitfish, catfish, gar, turtle, lure buttons; auto-feed; cinematic, water effects, wireframe toggles.

### 1.6 Renderer and global settings (941-977)

```js
const renderer = new THREE.WebGLRenderer({ canvas, antialias: true });
renderer.outputColorSpace = THREE.SRGBColorSpace;
renderer.toneMapping = THREE.ACESFilmicToneMapping;   // AgX tried 2026-10-29, paler and flatter
renderer.toneMappingExposure = 1.05;
renderer.shadowMap.enabled = true; renderer.shadowMap.type = THREE.PCFSoftShadowMap;
const WATER = new THREE.Color('#183332');
scene.background = new THREE.Color('#081011');
const FOG = 0.8;
scene.fog = new THREE.FogExp2(WATER, FOG);
```

Tank constants (987): `TANK = { w: 1.2, h: 0.45, d: 0.45, water: 0.42 }`. `XL = (TANK.w - 0.9)/2 = 0.15`; `wideX = x => x + XL * clamp(x/0.3, -1, 1)` (the tank was laid out at 90 cm then widened).

## 2. Fish body construction

### 2.1 Species data and outline arrays (446-510)

All lengths are fractions of total length (TL = 1). `u` runs snout (0) to peduncle end (1) over the BODY (`bodyEnd` = 0.86, the caudal fin extends beyond). x = u * bodyEnd.

Largemouth bass `lengthM: 0.20`, `bodyEnd: 0.86`:

```js
profile: {
  u:      [0.00, 0.03, 0.08, 0.15, 0.25, 0.36, 0.48, 0.60, 0.72, 0.84, 0.93, 1.00],
  top:    [0.006, 0.031, 0.054, 0.080, 0.108, 0.126, 0.128, 0.115, 0.088, 0.060, 0.049, 0.047],
  bottom: [-0.024, -0.042, -0.062, -0.084, -0.103, -0.115, -0.116, -0.103, -0.078, -0.055, -0.046, -0.044],
  width:  [0.011, 0.026, 0.041, 0.054, 0.062, 0.065, 0.062, 0.053, 0.040, 0.025, 0.017, 0.013],
},
eye: { x: 0.09, y: 0.028, r: 0.0165 },
mouth: { cornerX: 0.128, cornerY: -0.036, tipY: -0.011, gape: 0.08 },
colors: { back: [52,64,30], flank: [146,156,86], belly: [236,233,216], stripe: [24,30,16],
          iris: '#b48d2c', fin: [118,124,88], finRay: [62,66,42], finPale: [178,176,140] },
irisRGB: [0.78, 0.55, 0.17], pattern: 'stripe', dorsalNotch: 0.58,
swim: { cruiseBL: 0.32, burstBL: 3.2, tailAmp: 0.08, wavelength: 1.0, breathHz: 1.1 },
```

Smallmouth bass `lengthM: 0.18`:

```js
u:      [0.00, 0.03, 0.08, 0.15, 0.25, 0.36, 0.48, 0.60, 0.72, 0.84, 0.93, 1.00],
top:    [0.006, 0.030, 0.051, 0.075, 0.100, 0.116, 0.118, 0.107, 0.083, 0.057, 0.047, 0.045],
bottom: [-0.022, -0.039, -0.058, -0.078, -0.096, -0.106, -0.107, -0.096, -0.073, -0.052, -0.044, -0.042],
width:  [0.011, 0.025, 0.040, 0.052, 0.060, 0.062, 0.059, 0.051, 0.038, 0.024, 0.016, 0.012],
eye: { x: 0.088, y: 0.027, r: 0.0168 },
mouth: { cornerX: 0.104, cornerY: -0.032, tipY: -0.010, gape: 0.07 },
colors: { back:[80,62,30], flank:[170,134,74], belly:[234,222,186], stripe:[52,38,18],
          iris:'#a8401c', fin:[140,112,66], finRay:[74,56,32], finPale:[192,172,128] },
irisRGB: [0.72, 0.24, 0.1], pattern: 'bars', dorsalNotch: 0.3,
swim: { cruiseBL: 0.4, burstBL: 3.4, tailAmp: 0.08, wavelength: 1.0, breathHz: 1.15 },
```

(top[0] is just above 0 and bottom[0] below 0 at u=0: the snout tip has a small height.)

### 2.2 Cross-section and profile interpolation

`monotoneCurve(xs, ys)` (891-908) is a monotone cubic Hermite (Fritsch-Carlson style) interpolator: slopes `m[i]` = average of neighbouring secants, zero where the secants change sign, and clipped when `a*a+b*b > 9` (`t = 3/sqrt(s)`). It never overshoots, which is why 12 numbers give a clean fish. Evaluate with the standard Hermite basis. Three curves per species: `fT` (top), `fB` (bottom), `fW` (width), all indexed by u.

```js
const pedMul = u => lerp(1, P.ped, smooth(0.72, 0.92, u));
top:    u => fT(u) * P.hs * (fT(u) > 0 ? pedMul(u) : 1),
bottom: u => fB(u) * P.hs * pedMul(u),
width:  u => fW(u) * P.ws * pedMul(u),
function sectionPoint(top, bottom, width, theta) {   // theta = 0 at the dorsal midline, PI at the belly
  const c = Math.cos(theta), s = Math.sin(theta);
  const y = c >= 0 ? top * Math.pow(c, 0.82) : bottom * Math.pow(-c, 0.72);
  const z = width * Math.sign(s) * Math.pow(Math.abs(s), 0.85);
  return [y, z];
}
```

So each cross-section is a super-ellipse-like loop: different exponents for back (0.82), belly (0.72) and flank (0.85). The belly is fuller (exponent 0.72) than the back. This is the core of the mesh shape.

### 2.3 Rings along the spine (2754-2870)

Constants: `NU = 150` rings, `NV = 72` vertices around each ring (73 with seam duplicate), `JM = 22` (column index of the lip line on one side), `JM2 = NV - JM = 50`, `HALF = 36`.

Ring placement along x: `u = 0.5 - 0.5*cos(PI * pow(s, 0.92))`, `s = i/NU`, `x = u * bodyEnd`. This is a cosine spacing (rings crowd at both ends, especially the head where the shape changes fastest).

Extra rings: a collapsed ring at `x = -0.0015` (snout cap, `y = tipY`, `z = 0`), then the 151 normal rings, then three tail flattening rings at `END + [0.004, 0.008, 0.012]` with height factor `[0.98, 0.94, 0.88]` and width factor `[0.62, 0.3, 0.1]` about the vertical centre `yc = (top(1)+bottom(1))/2`, then a collapsed ring at `END + 0.0135`. The tail end therefore flattens into a thin plate under the translucent caudal fin, so no round cut-off is seen through the fin.

Angular layout (warped so one column lies exactly on the lip line): 

```js
const thetaM = x => {   // the theta where the mouth line meets the body at x
  const xl = clamp(x, 0, cornerX), u = xu(xl), yl = mouthLine(xl);
  const th = yl < 0 ? Math.acos(-Math.pow(clamp(yl / S.bottom(u), 0, 1), 1/0.72))
                    : Math.acos(Math.pow(clamp(yl / Math.max(S.top(u), 1e-4), 0, 1), 1/0.82));
  return lerp(th, JM / NV * Math.PI * 2, smooth(cornerX, cornerX + 0.06, x));
};
const thetaOf = (j, x) => { const tm = thetaM(x), jj = j <= HALF ? j : NV - j;
  const th = jj <= JM ? jj / JM * tm : tm + (jj - JM) / (HALF - JM) * (Math.PI - tm);
  return j <= HALF ? th : Math.PI * 2 - th; };
```

`mouthLine(x) = lerp(tipY, cornerY, x / cornerX)` (a straight line from the snout tip to the mouth corner). `cornerX = M.cornerX * P.mouth`, `cornerY = M.cornerY * (0.9 + 0.1*P.mouth)`. Rows j in 0..22 sweep from the back midline to the lip line, 22..36 from the lip line to the belly, then mirrored.

Triangle winding `idx.push(a, d, b, b, d, c)` with `a = i*(NV+1)+j`, `b = a + NV + 1`, `c = b + 1`, `d = a + 1`.

### 2.4 Lower jaw as real geometry

The lip column is duplicated in front of the mouth corner (`mouthRings` = rings with x < cornerX; two duplicate vertices per such ring, `dupR`/`dupL` appended after the main grid). The index buffer is rewritten so the lower-lip quads use the duplicates, which opens a slit that can be pulled apart. Per-vertex weights (Float32Array per mesh):

* `jawW`: `below ? lowerW(x0) : 0` with `lowerW = x => 1 - smooth(cornerX, cornerX + 0.035, x)`; below = `dupLower || (j > JM && j < JM2)`.
* `protW` (upper jaw/premaxilla protrusion): `(1 - smooth(0, 0.016, dy)) * (1 - smooth(cornerX*0.55, cornerX, x0))` where `dy = y - mouthLine(...)`.
* `maxW` (maxilla): `smooth(0.008, 0.04, x0) * (1 - smooth(yU - 0.001, yU + 0.004, y))` for `!below && y < yU && x0 < cornerX + 0.002`, with `yU = lerp(tipY + 0.008, cornerY + 0.026, pow(t, 1.3)) + 0.005*sin(PI t)`, `t = clamp(x0/cornerX, 0, 1)`. Also `z *= 1 + 0.035*maxW`.
* `throatW` (hyoid/throat swell): `smooth(0.06, 0.1, x0) * (1 - smooth(0.2, 0.26, x0)) * smooth(0.55, 0.92, -cos(th))`.
* Lower jaw closes slightly outside the upper: radial factor `f` on the section: 0.99 on lip-line columns of the upper side, 0.996 beside them, 1.02 on the duplicates, 1.01 on the next-lower columns, blended by `smooth(0.004, 0.022, x0) * (1 - smooth(cornerX - 0.012, cornerX, x0))`. Protruding lower jaw tip: `x -= 0.0045 * (1 - smooth(0, 0.03, x0))` for `below && x0 < 0.03`.
* Hinge at `hingeX = cornerX + 0.008`, `hingeY = cornerY - 0.004`; maxilla pivot `pivX = 0.02`, `pivY = tipY + 0.01`.

### 2.5 Vertex colour used as baked detail/AO

The body has a `color` attribute (grey, multiplies the texture) acting as a hand-baked shading layer around the head: lip line 0.3 (and 0.72, 0.9 on neighbouring columns; the duplicate lower-lip column 0.3), maxilla edge lines `shade *= 1 - 0.6*max(g1,g2)` with 0.0042 soft width, preopercle groove `shade *= 1 - 0.38 * (1 - smooth(0.0008, 0.003, |x0 - flapHinge(a)|)) * tp` for `thR` between `TH_L = 0.95` and `TH_H = 2.5`, a soft shadow behind the gill-cover rim `1 - 0.42*(...)` over -0.002 to 0.011 behind `flapEdge`, nostrils at `[0.03, 0.55]` and `[0.041, 0.5]` (as fractions of `top`) darkened by `1 - 0.6*(1 - smooth(0.0012, 0.0026, d))`, eye socket rim `1 - 0.55*(1 - smooth(0.95, 1.45, de))`.

### 2.6 UV layout

`uv = (R.u, 1 - j/NV)`: the texture's U runs snout (0) to peduncle end (1) linearly in x/bodyEnd (not in ring index), and V wraps once around the body starting at the dorsal midline (v = 0 and 1, `theta = 0`), through one flank, the belly at v = 0.5, and the other flank. The painted texture is mirror-symmetric because the paint uses `c = cos(2*PI*v)`. Tail rings past the body end use `u = 1`. Gill covers use `uv = (x/END, 1 - th/(2PI))` so they pick up the same skin.

### 2.7 Mouth interior, tongue, gill arches (2872-2967)

* Mouth cavity: a copy of the head rings (`x <= 0.17`) with sections shrunk toward the vertical centre (`y = yc + (yy-yc)*0.86`, `z = zz*0.8`), capped at both ends (`x = 0.004` and `0.172`), drawn `BackSide` with vertex colours: pale lining `[0.2, 0.205, 0.18]` to deep throat `[0.02, 0.024, 0.02]` by `pow(smooth(0, cornerX*0.85, x), 0.6)`, speckled `pad = 0.7 + hash*0.35` bands along both lips for the teeth, and on the side walls at the back red bands `[0.3, 0.03, 0.035]` with pale rakers `[0.42, 0.36, 0.3]` with `ph = (x - cornerX)*220`, `arch = |sin ph|^3`, `raker = |cos ph|^24`. Material `MeshStandardMaterial({ vertexColors, side: BackSide, roughness: 0.65, envMapIntensity: 0.15 })`. It carries the same jaw weights so it opens with the jaw.
* Tongue: 25 x 15 grid (`TN = 24`, `TA = 14`), x from `lerp(0.03, 0.108, s) * cornerX/0.128`, half width `0.008 * pow(sin(PI*min(1, 0.85s+0.08)), 0.6)`, height `0.0055 * pow(sin(PI*min(1, 0.9s+0.05)), 0.7)`, rests at `floorY(x) + 0.0012`, jaw weight `lowerW(x)`. Colour `0.3 - 0.18 s` greyish pink. Material roughness 0.45, DoubleSide.
* Four internal gill arch tubes (`TubeGeometry`, radius `0.0021 - a*0.0002`, 24 control points around the throat from `theta = 1.05` to `2PI - 1.05`, section scaled 0.74 / 0.7), at `x = min(0.168, cornerX + 0.016 + 0.008*a)`; texture 256x32: dark red `rgb(92,18,20)` with pale raker ticks `rgba(180,176,160, 0.3 + 0.25*hash)` every 5 px (1.4 wide, 12 high). Jaw weight `lowerW(x)*0.6` for vertices below `cornerY`.

### 2.8 Gill covers and gills (2969-3058)

Cover (operculum) outline, `a` = 0 top to 1 throat end:

```js
const TH_L = 0.95, TH_H = 2.5;
const flapEdge  = a => 0.208 + 0.046 * Math.pow(Math.sin(Math.PI * a), 0.6) * (1 - 0.3 * a);
const flapHinge = a => 0.15  + 0.018 * Math.sin(Math.PI * a * 0.9);
```

Flap mesh per side: `NA = 40` steps along `a`, `NB = 14` across (+1 skirt row, so 16 rows per column). Each vertex lies on the body surface `surf(x, th)` at `x = lerp(flapHinge(a), flapEdge(a), b)`, `th = lerp(TH_L, TH_H, a)` (mirrored by `2PI - t` for the other side), lifted along the surface normal by `off = (0.0013*b^1.4 + 0.0007*sin(PI b)) * pow(sin(PI a), 0.35)` (skirt row 0.0001). Per-vertex animation weight `fW = b^1.3 * sin(PI a)^0.6` (skirt x0.85), and `fN` = surface normal. Vertex colour (grey) 1 inside, `lerp(1, 0.68, (b-0.86)/0.14)` near the rim, 0.4 on the skirt. Material = `makeSkinMat` with `clearcoat 0.15`, `sheen 0`, `roughness 0.55`. The cover is a thin raised layer so its edge casts a soft shadow, which looks very real.

Gills under the cover (only visible when `flare > 0.07`, mesh `visible` toggled): a dark lining sheet `#1c0507` (roughness 0.7, DoubleSide) then 4 arches (`k = 0` outermost), each with 56 filament pairs. Colours: `deepRed [0.26, 0.018, 0.03]`, `tipRed [0.8, 0.1, 0.12]`, `raker [0.74, 0.64, 0.6]`, `bone [0.62, 0.36, 0.36]`; shade `0.82 + 0.3*hash`, fade `1 - 0.13k`; per arch `lift0 = 0.00016 + (3-k)*0.00005`, `fanTip = 0.72 - 0.14k`, `fanBase = 0.2 - 0.04k`, `edge = flapEdge(a) - 0.0025 - k*0.0028`, `base = edge - 0.021 - k*0.002`, `tipX = lerp(base, edge, 0.72 + 0.28 sin(PI a))`. Filaments are two triangle quads each (two hemibranch rows splayed `span*0.18` apart), the arch bar is a quad, a raker triangle every other filament. Material `MeshStandardMaterial({ vertexColors, roughness: 0.36, DoubleSide, envMapIntensity: 0.5 })`.

### 2.9 Eyes (3102-3132)

`SphereGeometry(E.r, 48, 32)`, `scale.set(1, 1, 0.55)` (flattened into the head), placed at `[E.x, E.y*P.hs, side*(zE - E.r*0.2)]` where `zE = width(eu) * pow(sqrt(1 - cE^2), 0.85)` and `cE = pow(clamp(ey/top, 0, 1), 1/0.82)` (the point on the section at the eye's height). Colour by angle `ang` from the pole facing out: `< 0.47` pupil `[0.015,0.015,0.015]`; `0.47 to 1.12` iris: `t = (ang-0.47)/0.65`, `streak = |sin(az*9 + hash2(round(az*40),3)*2)|^10 * 0.45`, `ring = (1 - smooth(0, 0.12, t))*0.35 + smooth(0.7, 1, t)*0.65`, `m = (0.8 + 0.3*vnoise(az*6+10, t*4)) * (1 - streak) * (1 - ring)`, colour `irisRGB*m + [0.04,0.03,0.02]`; beyond that sclera/rim `[0.05, 0.045, 0.03]`. All pushed through `pow(c, 2.2)` (sRGB to linear) for vertex colours. Material `MeshPhysicalMaterial({ vertexColors, roughness: 0.28, clearcoat: 1, clearcoatRoughness: 0.02, envMapIntensity: 1.4 })`. Eyes are NOT children of the deforming body; each frame their rest position is run through the same `deform()` and they rotate to track a gaze point (section 5.7).

## 3. Fins

### 3.1 Geometry (grid between a base curve and a tip curve)

`gridGeometry(nt, nr)` makes an `(nt+1) x (nr+1)` grid with `uv = (i/nt, j/nr)`: `i` runs along the fin base, `j` runs from the base (0) to the free edge (1). Indices `a, b, d, b, c, d`. `fillFin(rest, nt, nr, base(t), tip(t, b))` fills `rest[k] = lerp(base, tip, r)`. So every fin is a thin flat sheet defined by two functions. All are in the z = 0 plane (the midline) except paired fins.

Fin definitions (fish body units), (nt, nr) grid:

* `dorsal1` (spiny) 40 x 10: base `x = lerp(0.29, 0.5, t)`, `y = top(x) - 0.004`; height `h = 0.074 * (t < 0.28 ? 0.35 + 0.65*smooth(0, 0.28, t) : 1 - dorsalNotch*(t - 0.28)/0.72)`; tip `= [bx + h*sin(0.5), by + h*cos(0.5), 0]` (raked back by 0.5 rad). dorsalNotch 0.58 (largemouth), 0.3 (smallmouth).
* `dorsal2` (soft) 40 x 10: `x = lerp(0.505, 0.705, t)`, `h = 0.07 * (0.72 + 0.28*sin(PI*min(1, 1.6t))) * (1 - 0.6*smooth(0.55, 1, t))`, rake 0.62.
* `anal` 30 x 10: `x = lerp(0.585, 0.715, t)`, `y = bottom(x) + 0.004`, `h = 0.056 * (t < 0.2 ? 0.55 + 2.2t : 1 - 0.65*(t-0.2)/0.8)`, tip `[bx + h sin 0.62, by - h cos 0.62]`.
* `caudal` 36 x 16: base `[END - 0.014, lerp(yB, yT, t)*0.86, 0]` with `yT = top(xu(END-0.012))`, `yB = bottom(...)`; `a = (t-0.5)*1.15`, `len = 0.15 * (0.74 + 0.36*(2t-1)^2) * (1 - 0.08*|2t-1|^8)`, tip `[bx + len cos a, by + len sin a, 0]` (a slightly forked, fanned tail).
* Pectorals `pec1`, `pec-1` 20 x 10 (dynamic): base at `x = pecX + 0.004t`, `pecX = 0.25`, `y = pecY + (t-0.5)*0.02`, `pecY = -0.035*hs`, `z = side*(|zz| - 0.002)` where `zz` is the section point at `theta = PI/2 + 0.55`; tip `len = 0.066 * (0.6 + 0.4 sin(PI(0.15+0.85t)))`, tip `[bx + len cos(ang), by + len*(-0.12 - (0.5-t)*0.5), bz + side*len*sin(ang)]`. `ang` is the live pectoral angle (`swim.pecA` or `swim.pecB`); the grid is rebuilt every frame.
* Pelvics `pel1`, `pel-1` 16 x 8 (dynamic): base `x = 0.305 + 0.02t`, `y = bottom*0.93`, `z = side*0.012`; `len = 0.052*(0.65 + 0.35 sin(PI t))`; tip `[bx + len*0.78, by - len*(0.42 + 0.2(1-t)), bz + side*len*(0.22 + 0.2*ang)]`, `ang = swim.pel`.

### 3.2 Translucency and rays (finTexture, 2632-2691)

384x384 canvas, one per fin. `mem(t)` is the membrane outline with scalloped trailing edge: `ph = (t*rays)%1; dd = |ph - 0.5|*2; mem = 1 - notch*dd^1.4` (so between rays the membrane is cut back by `notch`). Alpha per pixel: `a = (lerp(baseAlpha, tipAlpha, r^0.7) + margin*0.3) * edge` with `r = 1 - y/S`, `edge = 1 - smooth(m - 0.04, m, r)`, `margin = smooth(m - 0.12, m - 0.02, r)*0.35`, `dk = 1 - margin`, noise `n = 0.82 + fbm(t*24, r*10, 3)*0.36`; colour `base * n * dk`. Then 260 pigment speckles (`ray*0.8`, alpha 0.25 to 0.55, radius `(0.8+1.4h)*S/256`). Then rays: spiny fins get a single stiff dark ray with a pale highlight `rgba(225,220,190,0.22)` beside it; soft fins get a ray that forks at `S*0.45` into two thinner branches spread `S/rays*0.17`, drawn in 8 short pieces of falling width/alpha (soft shoulder `w*2.2` at `a*0.22`, core `w` at `a*0.6`), with faint joints `rgba(30,30,24,0.1)` every `13 + k%3` px. Per-fin params (largemouth): dorsal1 rays 10 notch 0.38 tipAlpha 0.5; dorsal2 rays 13 notch 0.05; anal rays 12 base `finPale`; caudal rays 17 notch 0.04 tipAlpha 0.45 baseAlpha 0.95 ("fleshy and opaque where it meets the body"); pectoral rays 15 base average of fin and finPale tipAlpha 0.16 baseAlpha 0.44; pelvic rays 6 base `lerp(fin, finPale, 0.6)` tipAlpha 0.2 baseAlpha 0.48. Defaults `tipAlpha 0.35`, `baseAlpha 0.66`.

### 3.3 Fin material (3062)

```js
backlit(new THREE.MeshStandardMaterial({ map, emissiveMap: map, emissive: new THREE.Color(1,1,1), emissiveIntensity: 0.16,
  transparent: true, side: THREE.DoubleSide, depthWrite: false, roughness: 0.55, alphaTest: 0.01, envMapIntensity: 0.3 }))
```

`mesh.renderOrder = 2`, `castShadow = false` ("a shadow-map cast would black out the flank under the dorsal"). `backlit(mat, k=0.8)` (2621) injects after `lights_fragment_end`:

```glsl
float tr = pow(clamp(dot(normalize(vViewPosition), -directionalLights[0].direction), 0.0, 1.0), 3.0);
reflectedLight.indirectDiffuse += diffuseColor.rgb * vec3(1.15, 1.05, 0.7) * tr * 0.80;
```

so a fin glows warm when the light is behind it relative to the camera. The same trick (exponent 2, factor `tr*0.55 + 0.12`, tint `vec3(0.95,1.05,0.7)`) is used on every plant leaf.

### 3.4 Animation of fins (updateFish, 3295-3304; stepBass 8951-8968)

* Static fins (`dorsal1`, `dorsal2`, `anal`) have `fold`: `{dorsal1: -1.0, dorsal2: -0.55, anal: 0.5}`. Each frame rays are rotated about the fin base vertex by `ang = fold * (1 - swim.erect) * r^0.8` (r = 0 at the base, 1 at the free edge), so the fin folds down when `erect` is low (bursting) and stands when high.
* Flutter: `z += sin(t*6.0 - tt*7 + r*2) * r^1.5 * 0.003 * (0.5 + 0.5*swim.erect)`.
* Caudal extra: `z += swim.amp * 0.55 * r*r * (0.5 + 0.9*|2tt-1|) * sin(2PI/(wavelength*P.wave) - swim.phase - 1.2)` (a flex of the tail rays that lags the body wave).
* After this, every fin vertex also goes through `deform()` (the body wave), so fins ride on the same wave as the body at their x.
* `erect` targets per state: `{hover:1, rest:0.9, cruise:0.8, burst:0.2, glide:0.45, orient:1, stalk:1, coil:1, strike:0.15, brake:1, swallow:0.6, shake:1, inspect:1, guard:1, yield:0.4}`, 0.9 when swimming in place, 1 during a yawn; `erect += (erT - erect)*min(1, dt*4)`.
* Pectorals: `pecBase = fast ? 0.1 : calm ? 0.75 : (stalk or coil) ? 0.55 : 0.35`; `pf = calm ? 1.8 : stalk ? 1.4 : 0.8` Hz, `pa = calm ? 0.45 : stalk ? 0.3 : 0.12`; `brake = fast||still ? 0 : clamp((speed - want)/0.08, 0, 1)*0.6`; `turnIn = fast ? 0 : clamp(yawRate*0.9, -0.5, 0.5)`; `pecA += (pecBase + brake + max(0,turnIn) + pa*sin(2PI*simT*pf) + flut - pecA)*pk`, `pecB` the same with `max(0,-turnIn)`, `+1.9` phase, `-flut`; `pk = min(1, dt*(fast ? 14 : 6))`; `flut = fast ? 0 : 0.16 sin(2PI*3.1 simT) + 0.1 sin(2PI*4.7 simT + 1.1)`. Pelvic `swim.pel = fast ? 0 : 0.5 + 0.3 sin(1.3 simT) + brake*0.4`.
* Flare of the gill covers via the cover vertex weights: `x,y,z += flapN * flare * flapW * 0.019`, plus `x += 0.25 * f`.

## 4. Skin textures (all canvas painted, all CPU, done once at build time)

### 4.1 Bass skin, `paintBody` (2455-2618)

Three passes at 1024x512 (colour field), then 2048x1024 (scales on top), plus bump, a surface (roughness and clear-coat) map and a normal map for the clear coat. Inputs: `dark = P.dark` (0.62), `stripe = P.stripe` (0.8), `BARS = pattern === 'bars'`.

Pass 1, per pixel `u = (px+0.5)/W`, `v = (py+0.5)/H`, `th = 2PI v`, `c = cos(th)`:

* Zonal colour: `n1 = fbm(u*14, v*9+3, 3)`; `d = c + (n1 - 0.5)*0.22`; `kf = smooth(-0.62, -0.22, d)`; `kb = smooth(0.12, 0.78, d)`; colour = `lerp(lerp(belly, flank, kf), back, kb)`. `backC = back * (1.25 - dark*0.6)`, `flankC = flank * (1.15 - dark*0.4)`, `bellyC = belly`.
* Brassy sheen low on the flank: `gold = smooth(-0.4,-0.12,d) * (1 - smooth(0.12,0.4,d)) * (BARS ? 0.3 : 0.2)` toward `[196, 176, 96]`.
* Dorsal mottling: `mot = smooth(0.52, 0.7, fbm(u*26+11, v*18, 3)) * smooth(-0.15, 0.25, d) * (0.25 + dark*0.35)`.
* Largemouth lateral stripe (jagged, broken): `dc = 0.03 + 0.04*sin(u*8 + 1)`; `hw = 0.09 + 0.07*fbm(u*34+5, v*4, 2)`; `blot = 0.35 + 0.65*smooth(0.32, 0.62, fbm(u*20+2, v*10+7, 3))`; `inBand = 1 - smooth(hw*0.55, hw, |c - dc|)`; `band = inBand * blot * stripe * smooth(0.2, 0.32, u) * (0.75 + dark*0.35)`.
* Smallmouth bars: `bu = (u - 0.3)/0.6`, `wob = (fbm(u*7+3, v*5, 3) - 0.5)*1.1`, `bar = |sin((bu*8.5 + wob)*PI)|`, `width = 0.3 + 0.35*fbm(u*30+1, 3, 2)`, `barK = (1 - smooth(width*0.4, width, bar)) * smooth(-0.04, 0.06, bu) * (1 - smooth(0.93, 1.06, bu))`, `breakUp = smooth(0.3, 0.6, fbm(u*26+4, v*14+2, 3))`, `band = barK * smooth(-0.55,-0.15,d) * (1 - smooth(0.55,0.9,d)) * (0.25 + 0.75*breakUp) * stripe * (0.42 + dark*0.3)`.
* Rows of faint spots below the band: `lowRows = smooth(-0.62,-0.46,d) * (1 - smooth(-0.14,-0.04,d)) * smooth(0.3,0.42,u)`; `spots = lowRows * max(0, sin(v*2PI*17))^6 * smooth(0.5, 0.72, vnoise(u*70, v*40)) * 0.32 * stripe`.
* Cheek lines: largemouth two angled lines behind the eye (`u < 0.36`: `fade = smooth(0.1,0.14,u)*(1 - smooth(0.28,0.36,u))`; lines at `c ~ 0.2 - (u-0.1)*0.4` and `-0.12 - (u-0.1)*0.5`, width 0.02 to 0.05, `*0.7*stripe`). Smallmouth: three dark bars fanning back and down from the eye (`[c0, slope]` = `[0.36,0.5]`, `[0.3,1.9]`, `[0.24,3.4]`; `du = u - eye.x/bodyEnd` between 0.012 and 0.19, `*0.75*stripe`).
* Head mottling `headMot = (1 - smooth(0.24,0.34,u)) * smooth(-0.3,0.2,d) * (0.18 + 0.3*fbm(u*40+9, v*22, 3)) * (0.6 + dark*0.6)`.
* Combine: `dk = clamp(mot + band + cheek + headMot + spots, 0, 0.92)`; `headTone = 1 - 0.16*(1 - smooth(0.2,0.34,u))*smooth(-0.5,0.1,d)`; final `rgb = lerp(rgb*headTone, stripeColor, dk) * (0.96 + hash2(px,py)*0.08)`.
* Bump seed (greyscale, 1024x512): `128 + (fbm(u*60, v*40, 2) - 0.5)*30 + (1 - smooth(0.2,0.3,u)) * (fbm(u*140, v*90, 2) - 0.5)*50` (stronger pitting on the head).

Pass 2: draw pass-1 canvases scaled to 2048x1024, then individual scales tail to head so each overlaps the one behind:

```js
const sP = SP.bodyEnd / 64;                        // about 64 scales along the lateral line
const perim = u => { a = max(fW(u),0.004), bb = max((fT(u)-fB(u))/2, 0.004);
                     return Math.PI * (3*(a+bb) - Math.sqrt((3*a+bb)*(a+3*bb))); };   // Ramanujan ellipse perimeter
const lateralC = u => 0.5 - 0.35 * smooth(0.3, 1, u);
for (u = 0.995; u > 0.285; u -= (sP/bodyEnd) * 0.82, ci++) {
  n = max(10, round(perim(u) / (sP*0.78))); step = 1/n; off = (ci%2)*step/2;     // staggered rows
  rx = (sP/bodyEnd) * W2 * 0.64; ry = step * H2 * 0.68;
  vLL = acos(lateralC(u)) / (2PI);   k = smooth(0.285, 0.33, u);
  for each r: v = (r*step + off) % 1; pore = |v - vLL| < step/2 || |v - (1 - vLL)| < step/2;
              scale(u + (hash2(ci,r)-0.5)*0.002, v, rx, ry, k, ci*977 + r, pore)
}
```

One scale is a radial gradient ellipse (centre `(-0.4,0)` offset, radius 1) tinted by the base colour under it: stops `0: base*1.04*lift, alpha 0.16k`; `0.55: base*lift, 0.12k`; `0.86: base*rim, alpha lerp(0.44, 0.22, pale)*k`; `1.0: base*rim, alpha 0`, where `lift = 0.94 + hash2(seed,17)*0.14`, `pale = smooth(110, 175, luminance)` (belly scales get fainter rims: `rim = lerp(0.8, 0.9, pale) + hash2(seed,23)*0.08`). The scale only lightly tints the skin so the pattern is not chopped into blocks. A pore (lateral line scale) is an extra ellipse `rgba(222,216,182, 0.22k)` of size `(0.3, 0.12)` at `(0.1, 0)`. The same scale is painted in the bump canvas with grey stops `164 -> 150 (0.7) -> 122 (0.9) -> 118 alpha 0`, `bk = k*lerp(1, 0.5, pale)` (shallower steps on the belly), pores darker `rgba(80,80,80, 0.5k)`. Each scale is drawn three times at `v`, `v-H2`, `v+H2` for vertical wrap. Cheek and gill cover scales: `sH = sP*0.6` from `u = 0.3` to `0.15` with `k = smooth(0.15,0.2,u) * (1 - smooth(0.3,0.55,c)) * smooth(-0.85,-0.6,c)`. Snout, maxilla and the top of the head remain smooth.

Pass 3: surface map (256x128) used for BOTH roughness (green channel) and clear-coat strength (red channel, glTF-style channels): `head = 1 - smooth(0.24, 0.33, u)`, `n = fbm(u*30, v*20, 2) - 0.5`, `R = 255*clamp(lerp(1, 0.35, head) + n*0.2, 0, 1)` (clear coat, 35 percent on the scaleless head), `G = 255*clamp(lerp(0.47, 0.66, head) + n*0.08, 0, 1)` (roughness 0.47 body, 0.66 head). Normal map for the clear coat (1024x512): the bump canvas downsampled, then central differences `dx = (h(x+1,y) - h(x-1,y))*0.014`, `dy` likewise, `n = (-dx, dy, 1)/len` encoded `128 + 127*n` (note green is `+dy`, not flipped). This makes glints break scale by scale.

Skin material (2715-2725), the bass body, caustic-injected at strength 0.75:

```js
MeshPhysicalMaterial({ map: bodyTex.map, bumpMap: bodyTex.bump, bumpScale: 0.9, vertexColors: true, side,
  roughnessMap: bodyTex.surf, clearcoatMap: bodyTex.surf, clearcoatNormalMap: bodyTex.coatN, clearcoatNormalScale: (0.35,0.35),
  roughness: 1, clearcoat: 0.3, clearcoatRoughness: 0.24, sheen: 0.05, sheenColor: '#b9c9a0',
  iridescence: 0.36, iridescenceIOR: 1.33, iridescenceThicknessRange: [220, 460],
  envMapIntensity: 0.55, defines: { SHADOW_FLOOR: '0.45' } })
```

(`flap` variant: no maps for roughness/clearcoat, roughness 0.5, clearcoat 0.25, sheen 0.)

### 4.2 Small fish skin (smallFishKit, 4460-4615)

Same pipeline, with `D.paint(u, c, n, side)` returning an RGB per pixel; per-species functions (shad, bluegill, longear, redear, crappie, fingerling, catfish, gar) written with the same `smooth`/`fbm` vocabulary: zonal colour `lerp(lerp(belly, flank, kb), back, k)`, an iridescent band, a gill-cover arc `gillEdge(G, c) = G.u0 + G.a*sin(PI*clamp((c - G.cBot)/(G.cTop - G.cBot), 0, 1))` with `gillFade`, a mouth line, a darker head top. Scales: `D.scales = { count, u0, rim, k(c), ll(u), ctenoid, cheek }`; scale gradient stops `0: base*1.07*lift alpha 0.4k`, `0.58: base*lift alpha 0.32k`, `0.86: base*rim alpha 0.62k`, `1: alpha 0`; ctenoid scales get 11 little dark teeth `arc(cos a*0.88, sin a*0.88, 0.055)` for `a` from -1.05 to 1.05 step 0.21, `rgba(18,20,12, 0.2k)`. Body texture u maps 0 to 0.8 of the model length (the body occupies x from 0.5 to -0.3).

Gizzard shad (the school species, 3907-3974) exact data:

```js
lengthM 0.06, kind 'school', wave [2.4, 40, 0.03, 9],      // [base Hz, Hz per m/s of speed, amplitude fraction of length, max Hz]
top: s => 0.012 + (s < 0.38 ? 0.158*Math.pow(Math.sin(s/0.38*Math.PI/2), 0.62) : lerp(0.158, 0.034, smooth(0.38, 1, s))),
bot: s => 0.012 - (s < 0.46 ? 0.166*Math.pow(Math.sin(s/0.46*Math.PI/2), 0.58) : lerp(0.166, 0.03, smooth(0.46, 1, s))),
wid: s => s < 0.3 ? 0.045*Math.pow(Math.sin(s/0.3*Math.PI/2), 0.6) : lerp(0.045, 0.014, smooth(0.3, 1, s)),
secPow: [0.8, 0.5, 0.7],     // [back, belly, side]: flat sides, rounded back, sharp keel
back [46,80,90] flank [176,186,190] belly [214,218,214] gold [196,176,120] spot [36,30,46]
skin: { roughness 0.26, metalness 0.6, clearcoat 0.45, clearcoatRoughness 0.2, iridescence 0.55, iridescenceIOR 1.33,
        iridescenceThicknessRange [240,520], envMapIntensity 1.15 }
eye: { x: 0.415, r: 0.032, yk: 0.25, dy: 0.016, iris: [0.22,0.21,0.16], rim: [0.06,0.065,0.07] }
```

Small-fish model units: total length 1, snout at x = +0.5, `s` runs 0 at the snout to 1 at the peduncle end at `x = 0.5 - 0.8*s`. The mesh has `NS = 44` rings at `s = pow(i/NS, 1.15)` (so tightly spaced near the head), `NV = 32` around, a collapsed snout ring `(0.5, snoutY, 0)`, a 3-ring thinning peduncle (`hk = 1 - 0.12t^2`, `zk = 1 - 0.78 t^0.8`, spacing 0.009) and a closing ring. The 32-vertex ring uses `sec(s, th)`: `y = c >= 0 ? mid + half*pow(c, pT) : mid - half*pow(-c, pB)`, `z = wid(s)*sign(sin)*pow(|sin|, pS)`. Section exponents `secPow` per species: shad `[0.8,0.5,0.7]`, bluegill `[0.75,0.68,0.66]`.

### 4.3 Environment textures (all painted, all procedural)

* Sand grains (1144-1172): 512x512, 8 px cells (`C = 8`, `G = 64` cells per side), Voronoi-like: for each pixel look in the 3x3 neighbourhood of jittered grain centres (`(cx+i+0.15+0.7*hash2(gx,gy))*C`), find nearest `d1` and second nearest `d2`, grain id from nearest. Palette `[[160,140,108],[176,158,126],[150,124,86],[134,100,64],[116,110,100],[190,176,150],[72,62,52]]` picked by `h<0.3:0, <0.52:1, <0.68:2, <0.8:3, <0.9:4, <0.97:5, else 6`; colour pulled 40 percent to `[162,142,110]`; `dome = clamp(1 - d1*d1*1.6, 0, 1)`, `gap = smooth(0, 0.18, d2 - d1)`, `k = (0.74 + 0.3*dome) * (0.78 + 0.22*gap) * (0.9 + 0.2*hash2(id,9)) * (0.95 + 0.1*hash2(x*7+3, y*5+1))`. Bump = `255*dome*gap`. Repeat `TANK.w/0.045 x TANK.d/0.045` (one tile = 4.5 cm), anisotropy 8. The sand shader samples the map twice (second one rotated `mat2(0.8,-0.6,0.6,0.8)`, scaled 2.63, offset `(0.37, 0.11)`) and mixes with `w = 0.45 + 0.25*sin(u*0.9 + v*1.3)` so no tile grid shows.
* Back wall (1219-1290): 2048x768 canvas. Vertical gradient `#33605b 0, #1f4441 0.35, #132d2f 0.75, #0b1a1b 1`. Side darkening (`rgba(4,12,12,0.55)` at both ends fading by 25 percent). Radial light pool at `(0.52W, -0.1H)` radius `1.25H` (`rgba(120,190,170,0.22)` to `rgba(70,140,125,0.08)` at 0.6). Far plants in three blurred layers `[[70 plants, depth 1, blur 16px], [45, 0.4, 8], [26, 0, 4]]`, each plant is a ribbon clump (bezier strokes, 55 percent), a rosette of ellipses (25 percent), or a stem column of ellipse whorls; colour `rgba(g*0.42, g, g*lerp(0.62,0.8,depth))`, `g = lerp(70, 40, depth)`, alpha `lerp(0.5, 0.18, depth)`. Then 9 dark blurred (22px) mounds, one blurred log, a green algae film gradient at the bottom (30px blur, `rgba(60,90,40,0.28)`), 10 soft leaning light wedges (40px blur, `rgba(160,220,200, 0.05 to 0.1)`), then ±3 grain noise. Shown as unlit `MeshBasicMaterial({ map, fog: false })`; its colour multiplier is driven by time of day (`wall * (1 - 0.3*storm)`). The two end panes show the same texture with `repeat (TANK.d/TANK.w, 1)`, `offset x 0.08 or 0.55`, colour `#83908e`.
* Light shaft texture (1443-1453): 128x256, `across = exp(-((u - 0.5 + (fbm(v*3,1.7,2) - 0.5)*0.08)/0.22)^2) * (0.85 + 0.15*fbm(u*3, v*2+4, 2))`, `down = (1-v)^1.5*0.85 + 0.15*(1-v)`, alpha = `255*across*down`, rgb white.
* Driftwood bark (1646-1684): 768x768, tileable around and along (3D noise on a circle). Colour from `wear = P(u,v,4,1.6,3,37)`: `rgb = lerp([64,45,30], [132,96,64], smooth(0.25,0.75,wear))`; lift `0.88 + 0.24*fib` (`fib = smooth(0.3,0.7, fine fibre noise)`); sun-bleached patches `bl = smooth(0.68,0.86,wear)*0.3` toward `[150,128,100]`; grey-olive film `smooth(0.55,0.8,...)*0.35` toward `[70,72,52]`; fine detail `m = (0.92 + 0.16*mott)*(0.93 + 0.14*fine)`; cracks `crack = pow(1 - |P*2 - 1|, 8) * smooth(0.4, 0.6, P(...,5,1.2,2,23))` and pits darken toward `[14,11,9]`. Companion bump (`0.55 + 0.18fib + 0.08fine + 0.12wear + 0.05mott - 0.55crack - 0.2pit`) and a roughness map (`0.86 + 0.1crack - 0.14bl - 0.05fib`). Material roughness 1 with `bumpScale 4`, `envMapIntensity 0.25`.
* Rock grain (1756-1768): 512x512, `n = fbm(x/22, y/22, 3)`; speckles from a 3 px cell hash: `h > 0.978` dark mica `0.42 + 0.15*h2`, `h > 0.78` pale feldspar `[1.12,1.08,1.0]`, `h < 0.12` warm `[1.04,0.96,0.92]`; `k = (0.86 + 0.24n)*(0.94 + 0.12*h2)`. Applied triplanar in the shader (see section 10).
* Fallen leaf (2307-2347): 512x256 canvas with an oak leaf (left half) and a pecan leaflet (right half), `alphaTest 0.5`, bump from veins, 900 mottling dots, a rotting margin (`rgba(45,36,28,0.45)` 16 px stroke), pale midrib and side veins, a few "grazed holes" cut out of the alpha with `destination-out`, a short stalk. Geometry per leaf: `PlaneGeometry(1,1,10,14)` bent with `h = cup*ax^2 + tip*max(0,t-0.65)^2*8 + tw*x*(t-0.5)*2 + ed*ax^6 + 0.012 sin(9y + 2v)` (three variants).
* Plant leaf textures (1923-1959): grey drawn (hue comes from vertex colours): eelgrass 64x1024 (7 parallel veins, middle one stronger; edges darkened), sword/fern 256x512 (midrib, arching side veins, vein net, optional brown sori), java moss 128x128 (recursive forked strands, alpha cut), hornwort a flat 4x4 grey.
* Floating plant leaf (8244-8253): 256x256 radial gradient `#5f8f34 -> #4c7d2a (0.8) -> #2f5419` with palmate veins and 400 faint dashes.
* Small bits: contact decal (64x64 radial gradient `rgba(0,0,0,1) -> 0.6 at 0.55 -> 0`), mussel shell (512x128 growth rings and rays), snail shell (256x16), crayfish carapace (512x256, tubercles, pits, cervical groove).

No separate normal maps exist for the environment; relief comes from `bumpMap` on the standard materials (sand, bark, rock, leaves, fish scales). The only normal map is the bass clear-coat normal map.

## 5. Swim animation

All bending is done on the CPU every (or every 2nd or 3rd) frame, by rewriting each vertex position from its rest position, then `computeVertexNormals()`. There is no vertex shader skinning for fish. Plants ARE animated in a vertex shader (section 8).

### 5.1 The travelling wave (3178-3201), exact

```js
function lateral(x) {      // x in body units (0 snout ... ~0.86 body end ... beyond for caudal)
  const k = Math.PI * 2 / (SP.swim.wavelength * P.wave);          // wavelength = 1.0 body length by default
  const env = 0.09 + 0.91 * x * x, denv = 1.82 * x;               // amplitude envelope grows quadratically toward the tail
  const sn = Math.sin(k * x - swim.phase), cs = Math.cos(k * x - swim.phase);
  const xb = x - 0.36;
  const c = swim.coil * swim.coilSign * 0.11, cp = Math.PI * 2 * 1.1 * x - 0.6;   // S-bend loaded before a lunge
  return [ swim.amp * env * sn + swim.bend * xb * xb + c * Math.sin(cp) * (0.3 + x),
           swim.amp * (denv * sn + env * k * cs) + 2 * swim.bend * xb + c * (Math.PI*2*1.1*Math.cos(cp)*(0.3 + x) + Math.sin(cp)) ];   // [lateral offset, its derivative d/dx]
}
function deform(out, o, x, y, z) {
  const [w, dw] = lateral(x), a = Math.atan(dw);
  const hx = 0.3 - x, lift = hx > 0 && swim.headUp > 0 ? swim.headUp * hx * hx / 0.3 : 0;      // head tips up in a strike/yawn
  out[o] = x - z * Math.sin(a); out[o + 1] = y + lift; out[o + 2] = w + z * Math.cos(a);
}
```

Meaning: the spine is displaced sideways by `w(x)`; each vertex is carried with the local tangent rotation `a = atan(dw/dx)` so cross-sections stay perpendicular to the spine (no pinching). x here is in body units (fish length = 1). The envelope `0.09 + 0.91 x^2` means at the snout the head sways 9 percent of the tail amplitude, at the end of the body (x = 0.86) about 76 percent, at the caudal tips (x about 1.0) 100 percent. Constant `swim.bend` adds a static parabolic curve centred at x = 0.36 for turning. `swim.coil` adds a second, slower sinusoid (1.1 cycles per body length).

Mapping to the meshes: all parts (body, jaw interior, gill covers, fins) run through `deform` with their rest positions after mouth, jaw and fin pose adjustments; `rest` is x (along the body), y (up), z (lateral). The inner group is turned by PI so that +x of the body maps to the swimming direction (snout at world +x of the root before yaw).

### 5.2 Frequency and amplitude versus speed (stepBass, 8938-8949)

```js
const bl = brain.speed / L;                                           // body lengths per second
const calm = !brain.still && ['hover','rest','orient','swallow'].includes(brain.state);
const hz = calm ? 0.9 : 0.75 + bl / 0.62;                             // tail beat frequency (Hz)
brain.ampK += (r.ampTarget - brain.ampK) * Math.min(1, dt * 3);       // smoothed state-requested amplitude factor
swim.phase += Math.PI * 2 * hz * dt;
swim.amp = sw.tailAmp * P.amp * brain.ampK * (brain.state === 'burst' ? 1 : clamp(0.55 + bl * 0.9, 0.55, 1.15));
swim.bend += (clamp(brain.yawRate * 0.05, -0.12, 0.12) - swim.bend) * Math.min(1, dt * 5);
swim.coil += ((brain.state === 'coil' ? 1 : 0) - swim.coil) * Math.min(1, dt * (brain.state === 'coil' ? 14 : 22));
swim.breath += Math.PI * 2 * sw.breathHz * (1 + 1.3 * brain.exert) * dt;
```

`tailAmp = 0.08` (8 percent of the body length as lateral amplitude at the tail). `ampTarget` values per state (set in `think`): cruise 1 (0.18 during glide phases), hover 0.18, rest 0.15, inspect 0.15, burst 1.45, glide 0.12, orient 0.2, stalk 0.4 (0.2 in ambush), coil 0.1, strike 2.0, brake 0.3, shake 1.3, swallow 0.15, guard 1.2, yield 1.1. At cruise speed 0.32 BL/s: `hz = 0.75 + 0.32/0.62 = 1.27 Hz` (the UI says "Tail 1.2 Hz"). At a strike of `strikeBL*1.3 = 6.5 BL/s` the beat is about 11 Hz with amp factor 2.

### 5.3 Small fish wave (poseSmall, 6010-6040)

Same idea in model space, using the base positions saved at build (`part.base`):

```js
const amp = len * (S.wave[2] + Math.min(0.05, f.speed * 0.2)) * (resident && speed < 0.02 ? 0.35 : 1) * (0.25 + 0.75 * f.glide);
const bend = clamp(f.turnRate * 0.004, -0.012, 0.012) * len * 12;
s = clamp((len*0.5 - b[x]) / len, 0, 1.05);                            // 0 at snout, 1 at tail tip
pos.z = b.z + amp * (0.08 + 1.1 * s*s) * Math.sin(6 * s - f.phase) + bend * s*s;
// paired fins scull: pos.z += side * (0.5 + 0.5*sin(f.pecPh + side)) * 0.35 * max(0, flap.x - b.x)
// soft dorsal/anal ripple when hovering: pos.z += rip * len * 0.1 * v*v * sin(b.x/len*13 + f.finPh)   (v = uv.y from fin root 0 to edge 1)
// barbels whisk: z += side*sin(pecPh*0.45 + side*0.7)*0.22*w; y += sin(pecPh*0.3+1.3)*0.12*w
```

It only displaces z (no tangent rotation). Frequency: `phase += dt * min(wave[0] + speed*wave[1], wave[3]) * 2PI * (0.3 + 0.7*glide)`. Shad `wave = [2.4, 40, 0.03, 9]` (2.4 Hz at rest, plus 40 Hz per m/s, capped at 9 Hz). Pectoral rate `pecHz` 1.2 Hz (2.4 hovering) with per-fish jitter `0.88 + 0.24*(0.5+0.5 sin(0.7 t + seed))`. Kick-and-glide for small fish: `gOn` toggles; on duration `(resident ? 0.7 : 1.3) + rand*1.3` s, off duration `(resident ? 0.35 : 0.18) + rand*(resident ? 0.6 : 0.3)`; `glide += ((gOn || !cruising ? 1 : 0.18) - glide) * min(1, dt*(gOn ? 5 : 3.5))`. Placement: `mesh.rotation.set(roll, yaw, pitch, 'YZX')`.

### 5.4 Heading, pitch, banking, momentum (bass; think 3706-3767, stepBass 8970-8987)

* Body orientation: `fishRoot.rotation.y = yaw`, `.z = pitch` (order 'YZX', so pitch is about the lateral axis after yaw), `.x = swim.bank`.
* Banking: `bankT = clamp(-(yawRate * (0.015 + 0.35*speed)), -0.26, 0.26)`; `bank += (bankT - bank)*min(1, dt*6)`. So a slow pivot stays level, a fast turn leans in up to 15 degrees.
* Heading from `fwdOf(yaw, pitch) = (cos yaw cos p, sin p, -sin yaw cos p)`.
* Yaw rate: `dy = wrap(desiredYaw - yaw)`; `cap = min(turnMax, pivotRate + speed/(turnRadiusBL*L))`; `wantRate = clamp(dy*1.3, -cap, cap)`; `yawRate += (wantRate - yawRate)*min(1, dt*(strike ? 10 : 2.2))`; `yaw += yawRate*dt`. `turnRadiusBL` 0.55 (largemouth), `pivotRate` 0.45 rad/s.
* Speed: `want *= 1 - 0.55*min(1, |dy|/1.8)` (slows into tight turns, except strike/burst); `speed += (want - speed)*min(1, dt*accel)`.
* Pitch: neutrally buoyant, flat when slow. `pitchCap = byState ?? 0.035 + 0.25*clamp((bl - 0.15)/0.9, 0, 1) + 0.5*|pitchBias|` with `byState = {orient: 0.06, stalk: 0.06 + 0.12*clamp(bl/0.5,0,1), coil: 0.16, strike: 0.45}`; `desiredPitch = clamp(clamp(atan2(dy, max(horiz, 0.05)), -0.4, 0.4)*pitchK + pitchBias, -pitchCap, pitchCap)`; `pitch += (desiredPitch - pitch)*min(1, dt*(strike ? 6 : 1.1))`.
* Tail-beat surge: `pos += fwd * speed * dt * (1 + 0.07*swim.amp/tailAmp * sin(2*swim.phase))` (twice per beat the speed pulses 7 percent).
* Momentum/slip through turns:

```js
brain.slip.addScaledVector(side, brain.speed * Math.cos(brain.pitch) * Math.sin(dYaw));   // side = (sin yaw, 0, cos yaw)
brain.slip.multiplyScalar(Math.exp(-dt * (brain.state === 'strike' ? 7 : 5)));
cap = 0.45 * brain.speed + 0.01; // clamp length; zero when resting settled
brain.pos.addScaledVector(brain.slip, dt);
```

  Small fish use the same with decay `exp(-dt*8)` and cap `0.35*speed + 0.005`.
* Level depth trim when not hunting: `pos.y += clamp((target.y - pos.y)*0.5, -0.008, 0.008) * (1 - 0.7*clamp(bl/0.8,0,1)) * dt`.
* A caught fish jolts the bass: `rotation.z += 0.07 e^(-6t) sin(2PI*2.2 t)`, `rotation.y += 0.035 e^(-5t) sin(2PI*7 t)`, `t = strikeT - capT`.

### 5.5 Mouth and gill motion (updateMouth 3206-3253, updateFish 3256-3294)

Timing state per bass: `swim.gape`, `flare`, `hyoid`, `headUp`, `strikeT`, `capT`, `gulpT`, `yawnT`.

* Breathing: `g = 0.05 + (0.08 + 0.08*exert)*max(0, sin(breath))`; `flareT = (0.12 + 0.3*exert)*max(0, sin(breath - 1.0))^1.5`. Breath frequency `breathHz*(1 + 1.3*exert)` (1.1 Hz). `exert` jumps +0.35 on burst, +0.6 on strike and decays `exp(-dt/14)`.
* Smoothing: `gape += (g - gape)*min(1, dt*rate)` with rate 7 normally, 60 in a strike, 22 during a gill flush; `flare += (flareT - flare)*min(1, dt*(rate > 7 ? 18 : 6))`.
* Strike sequence (`strikeT` runs from 0): jaws snap open over 0.05 s (`s = 1 - (1 - t/0.05)^2`), stay open; with a capture at `cT`: hold at `hold = clamp(capDepth/(gapeK*L), 0.5, 0.95)` while the prey is in; close; `shut = cT + (got ? 0.2 : 0.13)` (miss: `cT = 0.3`); the gill covers flare only after the jaws shut (`f` ramps 0.04 to 0.16 s after `shut`, decays over 0.44 s) to expel the water; strike ends at `shut + 0.65`.
* Swallow (`gulpT`): `g = max(g, 0.32*k*sin(t*PI*1.6)^2)` and `flareT = max(.., 0.5*k*sin(t*PI*1.6 - 0.9)^2)` for `t < 1.85` (about 3 gulps), then a flush at 1.95 s (`c = (t-1.95)/0.5`: `g = 0.55 sin(PI min(1, 1.6c))`, `flareT = sin(PI c)`), ends at 2.6.
* Yawn (`yawnT` over 2.2 s): `bell = sin(PI t)^1.6`, `g = 0.85*bell`, `flare = 0.75*sin(PI clamp(t-0.1, 0, 1))^2`; at cover only, chance per second `dt/25`, cooldown 35 to 65 s.
* Head lift: `wide = smooth(0.35, 0.9, gape) * (strike ? 0.11 : yawn ? 0.06 : 0)`; `headUp += (wide - headUp)*min(1, dt*(wide > headUp ? 40 : 10))` and applied in `deform` as `lift = headUp*hx^2/0.3` for `x < 0.3`. Hyoid (floor of mouth) lags the jaw: `hyoid += (gape - hyoid)*min(1, dt*(strike ? 22 : 8))`; the throat: `y -= throatW*hyoid*0.009`, `z *= 1 + throatW*(hyoid*0.16 + flare*0.06)`.
* Applied each vertex: `jawAng = (0.012 + 0.6*gape)*P.mouth`; `protrude = 0.042*gape*P.mouth`. Upper jaw protrusion: `x -= protW*protrude*0.92; y -= protW*protrude*0.22`. Maxilla: rotate about `(pivX, pivY)` by `-0.75*jawAng*maxW`, then `x -= 0.006*gape*maxW`, `z *= 1 + 0.18*gape*maxW`. Lower jaw: rotate about `(hingeX, hingeY)` by `jawAng*jawW`, then `x -= (0.004 + 0.012*(1 - smooth(0, cornerX, restX)))*jawW*gape`. Gill cover: `flare * flapW * 0.019` along the stored normal, plus `x += 0.25 f`.
* Parts that do not need updating every frame: interior/tongue/arches skipped 2 of 3 frames when `gape < 0.1` or camera farther than 0.4 m; gills `visible = flare > 0.07`.
* After deformation: `computeVertexNormals()` and a seam fix averaging the normals of the first and last column of each ring (`seam: { nR, NV }`).

### 5.6 The strike (state machine part, see section 6)

Ram-and-suction. `coil` 0.17 s (S-bend), then `strike` up to 0.6 s with `want = strikeBL*1.3*L*P.speed` (5.0 BL/s x 1.3 for the largemouth), `accel 38`, `turnMax 4.5`, `ampTarget 2.0`. The mouth opens only in the last instant: when `dP/closing < 0.07 || dP < 0.045 || timer < 0.22` (`closing = max(speed - prey.speed*0.5, 0.08)`). Open window `strikeT` 0.03 to 0.36: `reach = 0.018 + 0.028*gape`; prey within `reach*2.4` is sucked toward the mouth by `min(d, (1.4 - d/(reach*2.4))*1.1*gape*dt)`; within `reach` it is eaten. The captured fish animation (5793-5825): `T1 = 0.05, TH = 0.17, T2 = 0.3`; "how much is in" `ins = c < T1 ? 0.62*smooth(0,1,c/T1) : c < TH ? 0.62 + 0.14*(c-T1)/(TH-T1) : 0.76 + 0.5*smooth(0,1,(c-TH)/(T2-TH))`; fish yaw lerped to head-first alignment, squashed by `sq = smooth(T1*0.5, T2, c)*0.9` as `scale (lerp(1,0.9,sq), lerp(1,0.62,sq), lerp(1,0.8,sq))`, thrashing `phase += dt*2PI*(c < TH ? 15 : 8)`. Scales spill (`FLAKES.emit`, 8 to 12 flakes) and another 6 to 8 per side at the gill flush. Motion blur trail pass during `strikeT < 0.2` (section 9.9).

### 5.7 Eyes

Each frame: gaze point (the prey while hunting, else a glance 0.3 m ahead in the heading plus `swim.glance = {a: ±0.6 rad, b: ±0.2}` re-rolled every 0.8 to 3.0 s, plus `yawRate*0.8` anticipation). Per eye: `fwd = clamp(atan2(-dx, side*dz), -0.3, 0.55)`, `up = clamp(atan2(dy, hypot(dx,dz)), -0.3, 0.3)`, then `gazeY += (fwd - gazeY)*0.35`, `gazeX += (up - gazeX)*0.35` (saccade-like, frame-rate dependent) and `e.rotation.set(-side*gazeX, -atan(lateral(x)[1]) - side*gazeY, 0)`. The eye position itself is `deform()`ed so it rides the head sway.

## 6. Behaviour

Per-bass `brain = { pos, yaw, pitch, speed, yawRate, state, timer, target, ampK, still, cover, settled, notice, aimT, misses, ignoreT, prey, hunger, exert, yawnCool, want }`. `think(dt)` (3486-3784) returns the requested amplitude. Prey/targets are chosen with `Math.random`. Constants come from `SP.habits` (`H`) and `SP.swim`.

### 6.1 Habit tables

```js
// largemouth
habits: { yMin: 0.07, yMax: 0.26, hoverChance: 0.35, burstChance: 0.06, coverChance: 0.45, coverTime: [8, 18], glideK: 1.2,
  turnRadiusBL: 0.55, pivotRate: 0.45, sightRange: 0.45, sightAngle: 2.0, lateralRange: 0.14,
  reaction: [0.4, 1.0], stalkBL: 0.32, strikeDist: 0.12, giveUp: 14, strikeBL: 5.0, chaseBL: 1.6, pursuit: 0.25, below: 0.018,
  mealSize: 0.4, huntAbove: 0.3, hungerRecover: 150, gapeK: 0.105, coverPref: [1,1,1,1], territorial: 1, curious: 0 }
// smallmouth
habits: { yMin: 0.07, yMax: 0.27, hoverChance: 0.3, burstChance: 0.07, coverChance: 0.3, coverTime: [5, 11], glideK: 0.8,
  turnRadiusBL: 0.5, pivotRate: 0.5, sightRange: 0.5, sightAngle: 2.0, lateralRange: 0.14,
  reaction: [0.35, 0.9], stalkBL: 0.34, strikeDist: 0.13, giveUp: 12, strikeBL: 5.6, chaseBL: 2.6, pursuit: 0.85, below: 0.012,
  mealSize: 0.45, huntAbove: 0.3, hungerRecover: 140, gapeK: 0.11, coverPref: [0.5, 2.4, 0.8, 1.8], territorial: 0, curious: 0.12 }
```

Roam box `B = { x: TANK.w/2 - 0.14, z: TANK.d/2 - 0.075, y0: yMin, y1: TANK.water - 0.07 }` (centre-line limits), `brain.pos` is clamped to `[-B.x - 0.05, B.x + 0.05]` etc.

### 6.2 Time of day and hunger modulation

`TOD = { hour, night 0..1, feed 0..1 (peaks at dawn and dusk), label, dusk }` is written by `updateDay` from the light keys (night and feed columns of `DAYKEYS`, section 9.8). Temperature/weather activity `WX.act`.

* Hunger: `hunger = min(1, hunger + dt/hungerRecover * lerp(1, 0.35, night) * (1 + 0.8*feed) * WX.act)`; a meal subtracts `mealSize` (floor 0). So a hungry-to-full cycle is 150 s by day.
* Hunt threshold: `huntAbove = clamp(H.huntAbove - 0.15*feed + 0.25*night, 0.1, 0.6)`; hunting begins only when `hunger > huntAbove`.
* Senses: `senses(p) = d < lateralRange || (d < sightRange * lerp(1, 0.55, night) && bearing(p) < sightAngle)` where `d` is measured from the mouth (`pos + fwd*0.4*L`) and `bearing` is the angle between heading and the direction to p.
* Cover chance in cruise: `clamp(H.coverChance + 0.3*night + 0.1*(1 - night)*(1 - feed) - 0.15*feed, 0.2, 0.85)`; burst chance `burstChance * (night > 0.5 ? 0.3 : 1)`; cruise speed `* lerp(1, 0.7, night)`; rest time `* (1 + 2*night)`; the curious bronzeback inspects the glass only when `night < 0.5`.

### 6.3 Prey picking

`pickPrey()`: among alive school fish not in `drop` mode that the bass senses, `hunger >= f.sp.huntAbove` and `fitsMouth(f)` (`f.sp.depthM <= gapeK * L`, so bluegill need a grown bass), score = `distance(mouth) * (1 + 0.45*neighboursWithin0.045m) * (0.8 + 0.4*bearing/PI) * f.sp.preyPref`, lowest wins (stragglers are preferred over fish in the middle of a packed school). `preyPref`: shad 1, bluegill 2.5; `huntAbove`: shad 0, bluegill 0.8, crappie etc. A lure overrides if the bass "wants" it. Noticing takes `lerp(reaction[0], reaction[1], rand)` seconds (`brain.notice`), then `setState('orient')`; `brain.ambush` is set if the bass was settled at cover (`state === 'rest' && settled`).

### 6.4 State machine table (largemouth numbers)

| State | Enter (setState) | Speed `want` | turnMax | ampTarget | accel | Exit |
|---|---|---|---|---|---|---|
| cruise | `timer = 12`, `pickTarget()` | `cruiseBL*L*speed*(night:0.7)`; kick/glide: `kick` on for `lerp(1.2,2.6,r)/glideK` s, off `lerp(0.6,1.3,r)*glideK` s; when off `ampTarget 0.18, want *= 0.55, accel 0.6` | 0.6 (1.0 near wall/obstacle) | 1 | 1.5 | `dist < 0.07 || timer < 0`: `r = rand`; `rest` if `r < cover`; `hover` if `< cover + hoverChance`; `burst` if `< cover + hoverChance + burst`; else `cruise`; or `inspect` (curious) |
| rest | `pick` nearest cover spot, `timer = lerp(coverTime) * (1+2*night)`, `settled=false` | approach `cruiseBL*L*speed*clamp(dist/0.12, 0.25, 1)`; `settled` when `dist < 0.035`; settled: `want 0.002`, `ampTarget 0.15`, `turnMax = pivotRate*0.6`, `pitchK 0.15`, `pos.lerp(coverPos, min(1, dt*0.4))`, faces `cover.yaw`; if not settled after 25 s: cruise | | | | `timer < 0` and no yawn: 70% cruise, 30% hover. Territorial bass: if another non-hunting bass is within 0.13 m of its cover, `guard` (guardCool 40 s, sets `bully.pendingYield = 0.35`) |
| hover | `timer = 3 + rand*5` | 0.003, `turnMax 0.25`, `ampTarget 0.18`, `pitchK 0.2`, drifts heading by `sin(t/3)*0.3` | | | | 15% burst, else 50/50 rest or cruise |
| burst | `timer = 0.45 + rand*0.2`, far target (`> 0.35 m`), `exert += 0.35` | `burstBL*L*speed` (3.2 BL/s) | 2.4 | 1.45 | 6 | glide when timer ends or near wall/obstacle |
| glide | `timer = 1.2` | 0.02 | 0.7 | 0.12 | 1.2 | if `misses < 3 && hunger > huntAbove` and prey available: orient again; else 60% rest, 40% cruise |
| inspect (bronze) | target 7.5 cm in from front glass at `y` 0.12 to 0.26 | approach, then `want 0.002`, face the glass, glance `sin(simT*0.4)*0.25` | pivotRate | 0.15 | | after 4 to 8 s at the glass: cruise |
| guard | `timer 0.8` | `burstBL*0.55*L*speed` toward the intruder | 2.2 | 1.2 | 5 | `timer < 0 || dist < 0.06`: rest |
| yield | `timer 2.5`, target 0.3 m away from bully | `cruiseBL*2.2*L*speed` | 1.6 | 1.1 | 3 | timer: cruise |
| orient | `timer = giveUp (14)`, `aimT = 0` | 0.004 (turn in place), `turnMax = pivotRate*1.4` | | 0.2 | 2.5 | accumulates `aimT` while `bearingH < 0.3 rad` (0.55 for a lure); `aimT > 0.7` s (0.4 ambush, 0.25 lure) then `stalk`; timeout or prey beyond `sightRange*1.4`: `ignoreT = 4`, cruise. Depth trim `clamp((prey.y - y)*0.3, ±0.006)` |
| stalk | (chase: timer = giveUp) | `stalkBL*L*speed*clamp((d - strikeDist*0.6)/0.15, 0.25, 1)*(b > 0.6 ? 0.3 : 1)`; ambush `*0.2` (dropped if `d > 0.28`) | `pivotRate*1.6` | 0.4 (0.2 ambush) | 2 | when `d < strikeDist*(ambush 1.45 : chase 1.3 : 1.15)` and `bearingH < 0.42` and `bearing < 0.85` (or `d < strikeDist*0.55 && b < 0.9`): `coil` (chase: straight to `strike`); `b > 1.2`: re-`orient`; timeout/too far: cruise (`ignoreT 4`). Closes from below: `y += clamp((prey.y - below - y)*0.4, ±0.01)*dt` |
| stalk (chase) | after a miss with prob `pursuit`, `misses < 4`, prey within `sightRange` | `max(want, chaseBL*L*speed*(fleeing ? 1 : 0.6))`, `ampTarget 1.1`, `turnMax = pivotRate*3`, `accel 5`; gives up after 3.5 s | | | | |
| coil | `timer 0.17`, `coilSign = ±1` | 0 | `pivotRate*2` | 0.1 | 8 | strike |
| strike | `timer 0.6`, `exert += 0.6`, count a strike | `strikeBL*1.3*L*speed` | 4.5 | 2.0 | 38 | eat on contact -> swallow; or after `timer < 0 || sucked && strikeT > 0.38`: miss, `misses++`, brake |
| brake | `timer 0.35` | 0 | `pivotRate*3` | 0.3 | 9 | with prob `pursuit` (if `misses < 4`, prey within sight) chase-stalk; else glide |
| swallow | `timer 2.7`, `gulpT = 0`, meal counted | 0.01 with accel 24 then 7 then 2.5 (stops dead), `turnMax 0.55`, `ampTarget 0.15`, `pitchK 0.3`; heading turns `swTurn*1.4*smooth(0.1,1.2,2.7 - timer)` toward the nearer cover side and target `y - 0.25` | | | | `timer < 0`: `ignoreT = 6`, rest |
| shake (lure) | `timer 1.5` | 0.02, `yaw += cos(timer*26)*6*dt`, `ampTarget 1.3` | 0 | | | glide after throwing the lure, `ignoreT 10` |

Hold-at-cover details: yawn chance `dt/25` once `yawnCool` (35 to 65 s) elapses. "Watchdog": if the bass moved `< 0.01` m in 2 s while in cruise/burst/glide (or unsettled rest), `unstickT = 2.5`, cruise toward `(0, 0.2, 0.05)` with `turnMax 1.6`, `want <= 0.02`.

### 6.5 Steering: glass and obstacle avoidance

```js
const look = 0.1 + brain.speed * 0.8, ahead = pos + f * look;           // look-ahead probe
dir = horizontal unit vector to target;
px = |ahead.x| - (B.x + 0.03); pz = |ahead.z| - (B.z + 0.02);
if (px > 0) dir.x -= sign(ahead.x) * px / 0.04;  if (pz > 0) dir.z -= sign(ahead.z) * pz / 0.03;   // push off the glass
ob = obstaclePush(ahead, 0.035); oh = obstaclePush(pos + f*0.45*L, 0.02);
if (depth > 0) { pv = ob.v + 2*oh.v; dir.x += pv.x*25; dir.z += pv.z*25; pitchBias = clamp(pv.y*20, -0.3, 0.3) }
```

Hard constraints after movement: the pose is pushed out of obstacles at points along the body `[[0.47, 0.009], [0.42, 0.014], [0.2, 0.024], [0, 0.028], [-0.2, 0.022], [-0.45, 0.013]]` (offset in body lengths, margin in metres), two passes. Snout and tail points are pushed off the glass (`gx = TANK.w/2 - 0.012`, `gz = TANK.d/2 - 0.012`, at `+0.45L` and `-0.62L`).

`obstaclePush(p, margin)` (1607-1628) returns `{ v: push vector, depth: deepest overlap }` over two lists: `OBST` (static: driftwood as capsule segments `{a, b, r}` with per-segment measured radius, and rocks as a star-shaped radius table `{c, star, nA=24, nE=12, r}` sampled at azimuth and elevation) and `DYN` (rebuilt each step by `setDyn`: the other bass, catfish, gar, turtle, resident sunfish as spheres `r 0.012`, a lure it is not after, the crayfish as a sphere `r 0.03`). The rock's reach in a direction is the max of the four surrounding cells (conservative near the sand). `DYN.push({a: other.pos + fwd*0.4*other.L, b: other.pos - fwd*0.42*other.L, r: 0.02})` for the other bass.

### 6.6 Target selection

`pickTarget(far)`: up to 20 tries; `y = rand < 0.7 ? clamp(pos.y + (rand*2 - 1)*0.05, yMin + 0.01, yMax) : lerp(yMin + 0.01, yMax, rand)` (a layer-keeping fish), `x,z` uniform in `±B`; reject if `obstaclePush(v, 0.06).depth > 0`; if `far`, require `distance > 0.35`. Cover spots (4 for the bass, 6407-6409 hold positions `spot(x,y,z, faceX, faceZ, pref)` with `yaw = atan2(-(fz - z), fx - x)`): `(-0.2-XL, 0.068, -0.045)` facing `(0.1, 0.12)` pref 2.4 (cave under driftwood); `(0.15+XL, 0.085, -0.03)` facing `(0, 0.15)` pref 1.3; `(wideX(0.06), 0.1, -0.13)` facing `(-0.05, 0.1)` pref 1.0; `(-0.27-XL, 0.07, 0.07)` facing `(0.05, 0.05)` pref 0.8. Choice: minimise `dist * (0.6 + rand*0.8) / (spot.pref * H.coverPref[i])`; skip spots taken by another resting bass.

### 6.7 Small fish (schooling) behaviour table (updateSchool 5764-6008)

School fish modes: `drop` (sinks from surface for `timer` s, `want 0.04`, `desired = (cos yaw, -0.8, -sin yaw)`), `school` (boids), `flee`; residents (`kind 'resident'`) hold at home spots.

Boids (`mode === 'school'`, shad):

```js
desired = normalize(goal - pos) * 0.7
desired += (centre - pos) * 2.5 * (1 + schoolGoal.alarm) * (1 + 1.1*dusk)      // cohesion
desired += heading * 1.8 * (1 + 0.5*dusk)                                      // alignment (average unit heading)
gap = 0.03 - 0.007*dusk;  for neighbour closer than gap: desired += d * min(0.0009*(gap/0.03)^2/(l*l), 1.5)/l   // separation
if (distance to nearest big bass mouth < 0.14 and it is not resting) desired += away * 0.8*(1 - d/0.14)           // keep wary distance
want = cruise(0.04) * (1 + alarm*0.8) * lerp(1, 0.6, night) * (0.75 + 0.4*max(0, sin(t*(1 + 0.6*rand_i) + seed)))   // easy spurts
```

School goal: a point re-rolled when the school centre is within 0.06 m of it, after 9 s, or if inside an obstacle; new goal `x,z` uniform in the roam box, `y = lerp(0.12, 0.33, alarm > 0.3 ? 0.8 + rand*0.2 : rand*(1 - 0.45*dusk))`. `alarm` decays `dt/8`.

Alarm and flee: `alertDist 0.075`, `alertSpeed 0.25`; a threat (nearest bass mouth, catfish, turtle head, gar jaws unless hanging) triggers `alarm(f)` if `(threat.speed > alertSpeed && dist < alertDist*2.2) || dist < alertDist*0.4`; reaction delay `0.04 + rand*0.12` s (a C-start), then `mode = 'flee'` for `0.35 + rand*0.3` s: `flee` speed 0.6 m/s, initial speed `flee*0.6`, `fleeDir = normalize(away + random(±0.8 x/z, -0.2..0.6 y))`, turn rate 10 rad/s, `schoolGoal.alarm = 1`, and any school fish within 0.12 m are alarmed too ("flash expansion").

Residents (sunfish): hold at `home` on sculling pectorals, face `faceYaw` roughly toward the front glass with a slow sway `sin(t*(0.18+0.14r) + seed)*0.15 + sin(0.47t + 2.1 seed)*0.06`, peck (`peck = 0.3` dart head down at pitch -0.65) with probability `dt/7*(1 - 0.8*night)`, move home every `(8 + rand*14)*(1 + 2*night)` s, repel each other within 0.07 m, retreat from a bass within 0.16 m.

Steering common to all small fish: turn rate cap 3 rad/s (flee 10); smoothed steering `steer.lerp(desired.normalize(), min(1, dt*2.5))` (flee: 1); `turnRate += (clamp(dy*2, -turn, turn) - turnRate)*min(1, dt*(flee ? 30 : 4))`; pitch cap `0.08 + 0.35*clamp(speed/0.15, 0, 1)` (0.6 in flee/drop); obstacle probe `obstaclePush(pos + fwd*0.035, 0.02)*60`; plants: a clump within `r + 0.014` of the point 3 cm ahead nudges the fish aside by `1.6*(1 - d/R)` (not while fleeing); bodies of big fish: repulsion `2.5*(1 - gap/0.035)` and a hard push-out if overlapped; walls `desired -= sign * 2` beyond the roam box `PB = {x: B.x - 0.02, z: B.z - 0.01}`; depth `y` kept within `[yMin, water - 0.03]` (`+1.5` or `-1.5` bias).

Shad flash (silver roll): probability `dt/4.5` per school fish (and `4*dt` while fleeing) to start a 0.45 s roll with `roll = 0.8*sin(PI*fl/0.45)`; at 0.08 s a neighbour within 0.07 m catches it with probability 0.6 after a delay of `0.06 + rand*0.1` (a ripple of silver through the school). Added roll from turns: `clamp(-turnRate*0.06, -0.5, 0.5)`.

Feeding cycle (test harness for the game): a school of 4 shad (max 9) drops from above when the tank has no shad; wait `30 to 50` s scaled by `feeder.rate = lerp(1, 0.25, night)*(1 + feed)`.

## 7. Prey and other animals

### 7.1 Shad school (3903-3974, 4617-4659)

Construction by `smallFishKit(SMALL_FISH.shad)` and `makePrey(KIT.shad)` (see 4.2). Meshes: body, one fin mesh each for dorsal (16 x 8), a long trailing dorsal "whip" filament (24 x 1), anal (20 x 6), caudal (24 x 10 deeply forked: `[-0.37 - 0.165*a^1.25, (2t-1)*0.19*a^0.25*(0.35 + 0.65a)]`, `a = |2t-1|`), pelvic and pectoral pairs (built at their root, rotated and offset by the layout table), eyes (sphere `r 0.032`, scaled `z 0.38`, vertex colour by angle: `ir = smooth(0.52, 0.6, a)`, `rim = smooth(0.8, 1.1, a)`, `fleck = 0.85 + 0.3*hash`), all merged into a `Group`. Fin materials are the same translucent+backlit as the bass. Fin sets are shared per species (geometry cloned per fish, positions copied into per-part `base` arrays so each fish can bend independently on the CPU). Per fish: `{ pos, yaw, pitch, roll, flash, speed, pecPh, mode, timer, react, phase, eaten, gone, seed }`. A warm-up fish of each kind is drawn once off-screen for 3 frames so shaders compile at load.

PREY spec: `lengthM 0.06, school 4, max 9, cruise 0.04 m/s, flee 0.6, alertDist 0.075, alertSpeed 0.25, yMin 0.12, yMax 0.33`. Bluegill 0.065 m, `count 2`, cruise 0.045, flee 0.5, alertDist 0.08; longear 0.06 m count 3; redear, crappie also resident; fingerling (young largemouth) 0.08 m for the adopt feature.

### 7.2 Catfish (4254-4352, 5562-5645)

Built with the same kit: body from `CAT_SHAPE` (monotone curves on `S = [0, 0.04, 0.1, 0.18, 0.28, 0.4, 0.55, 0.7, 0.85, 1]`, top `[0.002, 0.022, 0.046, 0.072, 0.094, 0.092, 0.082, 0.07, 0.056, 0.046]`, bottom `[-0.024, -0.04, -0.056, -0.068, -0.075, -0.074, -0.066, -0.054, -0.043, -0.035]`, width `[0.042, 0.06, 0.07, 0.068, 0.06, 0.05, 0.04, 0.029, 0.02, 0.014]`; an elliptical `round(s) = sqrt(1 - (1 - min(1, s/0.04))^2)` closes the snout), `lengthM 0.3`, `wave [0.9, 12, 0.03, 2.6]`, 72 rings with `ringPow 1.6`, barbels as `taperTube`s on both sides (long dark at the mouth corners, short on the snout, four pale under the chin) that sway in `poseSmall`. Behaviour: lives in a den (back left at `(-0.41 - XL, 0.05, -0.12)`, door `(-0.27 - XL, 0.05, 0.03)`); checked every 600 s, at night (`night > 0.8`) with 9% chance and at least 2700 s since the last visit it comes out for 150 to 300 s; prowls the bottom at `0.032 m/s` (0.045 going home) following the sand slope (`y = sandY + 0.03`, pitch follows `slope`, within +/-0.25), sweeps its head `0.12*sin(0.7t)`, with 30% chance at each waypoint roots in the sand for 2 to 5 s (nose-down pitch -0.22, kicks sand) and 25% chance rests 3 to 8 s propped on its pectorals (`y = sandY + 0.021`).

### 7.3 Alligator gar (4354-4440, 5646-5757)

`lengthM 0.55`, `wave [0.5, 7, 0.016, 1.8]`, 90 rings, armoured diamond scales drawn analytically in the paint function (`g1 = s*46 + th/PI*13`, `g2 = s*46 - th/PI*13`, seams where `min(frac(g1), frac(g2))` is small). Long body bent along a path: `f.bendPath(xb)` returns, for each x along the body, the position/heading of a point `xb` back on a racetrack loop of two straights (`X = 0.36`) and two semicircles (`R = 0.15`), so the long fish curves through the U-turns. Loop `garTrack(p)`: front straight, right semicircle, back straight, left semicircle. Behaviour: appears a few times a day for 200 to 360 s, fades in and out (`opacity` per material) at the dim back of the tank, cruises (`v 0.035`), hangs motionless like a log for long spells, rises to gulp air, snaps sideways at a shad that strays within reach.

### 7.4 Glass shrimp (4747-4845, 5070-5126)

Six, about 2.5 cm (`scale 0.8` of 3.2 cm). Parts: carapace (shell tube `shellTube` along a curve with elliptical sections `[ry, rz]`, per-vertex colour with banded joints), abdomen tube of 5 curved points `[[0,0,0],[-0.005,0.0004,0],[-0.0095,-0.0003,0],[-0.0132,-0.0016,0],[-0.0158,-0.0029,0]]` with radius `0.0021*(1 - 0.58t)*(1 + 0.07 cos(t*6*2PI))`, tail fan (3 flat ellipsoids), rostrum, stalked eyes (sphere 0.00068), antennae (`taperTube`, 30 segments), 5 pairs of walking legs, 5 pairs of swimmerets, a dark gut tube and a liver blob drawn at `renderOrder -1` inside the clear shell. Glass-clear material: `MeshPhysicalMaterial({ vertexColors, transparent, opacity 0.32, roughness 0.1, clearcoat 1, clearcoatRoughness 0.06, envMapIntensity 0.9, depthWrite false, DoubleSide })`, caustic strength 0.5; vertex colour is kept dark (`k = 0.42 + 0.06c`) because a bright value read as paper specks. Animation: pivots (`rotation` on a hierarchy of Groups), legs step in a back-to-front wave `ph = gait - i*0.9 + (side > 0 ? 0 : PI)`, `rotation.y = side*0.35*sin(ph)` when walking; swimmerets `rot.z = (0.45 or 0.7)*sin(t*22 - i*0.9)`; modes: `pick` (dip head, work the front legs), `walk` (0.006 + 0.004*night m/s toward a target near home), `swim` (lifts 3 cm, glides, sinks), `flip` (tail snap away from a threat: `vel = away*0.32, vy 0.12`, `abdomen.rotation.z = -curl*1.6`), `rest`. Walkers follow the sand height and tilt with the slope `atan2(sandY(front) - sandY(back), 2*half)`; collision with rocks uses the measured outline and slides along the face.

### 7.5 Crayfish "Rusty" (4846-5252)

About 10 cm, dark red. Built from `shellTube` pieces (carapace, abdomen), taper tubes for legs, antennae, arms, palms and fingers (claws), a tail fan, stalked eyes, swimmerets. Texture per piece (`crayTex(kind)`, 512x256 colour + matching bump): mottling, 2600 pits, tubercles (`kind === 'claw' ? 3200 : carapace ? 2400 : 700`) denser on the back, a dark cervical groove, hinges between tail plates. Vertex colours `back [0.1, 0.012, 0.008]`, `side [0.22, 0.022, 0.012]`, `belly [0.36, 0.12, 0.06]` (x1.85). Modes: `den` (sits facing out, antennae sweeping; 20 to 60+ s), `forage` (walk to a spot or a fallen leaf), `pick`, `home` (turns and backs into the burrow in the last 7 cm), `threat` (a big fish within 0.13 m: turn to face, rear up, claws raised and opened), `flip` (tail-flip backwards when a lunge comes within 0.055 m, or `speed > 0.25 && d < 0.09`; `vel = away*0.45`, curl 1), `dig` (scoops spoil, adds mud pellets to the burrow ring, instanced), `molt` (rare, 22 s arching, leaves a translucent shed shell he later eats). Alternating tetrapod gait with `rot.y = side*0.28*sin(ph)`.

### 7.6 Lures (5255-5560)

An angler game, not needed. For the record: a 95 mm jerkbait shown at two thirds scale, worked with twitches and pauses; each bass independently decides hit, follow-and-refuse, or ignore. Skipped.

### 7.7 Others

Ramshorn snails (6162-6232): 4 snails on the glass, coil from a log spiral `r = r0*exp(0.095*th)` over 3.3 turns, soft body of ellipsoids, glide at up to 1.1 mm/s along the glass with random heading drift, pause often, tuck when a redear pecks. Freshwater mussels (6242-6368): 3 half-buried bivalves, valves are domed outline surfaces, siphons with 30 papillae, they shut instantly (rate 9) when something moves near, reopen slowly (0.35), clap occasionally and puff silt. Turtle (8635-8876): visitor with limbs on pivots. Water striders and a falling grasshopper (8381-8530): dimples press the surface film and cast ring-shaped caustic shadows on the sand (the `uDimple` uniform). All driven by the same pivot-hierarchy plus `sin` poses.

## 8. Environment

### 8.1 Dimensions and structure

Tank 1.2 x 0.45 x 0.45 m (w x h x d), water surface at y = 0.42, sand surface 1 to 6 cm. Camera mostly outside the front glass at z 0.5 to 1.4 m, or inside the water for follow cams.

### 8.2 Sand (1033-1217)

```js
function sandY(x, z) {
  const back = 0.5 - z / TANK.d;
  let y = 0.012 + 0.035 * back * back + (fbm(x*9 + 3, z*9, 3) - 0.5) * 0.012 + Math.sin(x*90 + z*30) * 0.0006;
  for (const [mx, mz, r, h] of SAND_MOUNDS) y += h * Math.exp(-((x-mx)**2 + (z-mz)**2) / (r*r));
  return y;
}
SAND_MOUNDS = [[-0.4-XL, -0.17, 0.07, 0.008], [0.28+XL, -0.05, 0.13, 0.005], [0.0, 0.13, 0.035, 0.003], [-0.12-XL, 0.06, 0.055, -0.004]]
```

Sand is banked up toward the back glass (0.047 at the back vs 0.012 at the front), with ripples and mounds. Mesh `PlaneGeometry(1.2, 0.45, 220, 110)` rotated flat, each vertex y = `sandY`, vertex colour = `(patch + front - mulm*0.3)*0.9` with `patch = 0.78 + 0.3*fbm(x*4+11, z*4, 4) + 0.06*(fbm(x*26-3, z*9+5, 2) - 0.5)`, `front = smooth(0.12, 0.215, z)*0.06`, `mulm` fine dark mulm around stones/wood (`SAND_MULM` list) and later `sandContacts` multiplies colour by `1 - 0.55*occ*(0.75 + 0.25*fbm)` where rocks (via the measured outline), plant stems, plant feet and the underside of wood meet it (3141-3176). The cut face of the sand against the glass (front and both ends) is a ribbon from the floor to the sand line with colour `0.96` fading to `0.66` toward the floor. Material: `MeshStandardMaterial({ map, bumpMap, bumpScale 0.8, vertexColors, roughness 0.95, envMapIntensity 0.4 })` with caustics 0.95.

Gravel (1867-1919): 4 pebble shapes (`smoothSphere(3)` displaced by `fbm3`, scales `sx [1, 1.15, 1.5, 1.1]`, `sy [0.62, 0.38, 0.5, 0.7]`, third shape with a broken face) as `InstancedMesh` x 170 total pebbles of size `0.003 + rand^2*0.008`, 110 clustered round rocks/wood within 9 cm, 60 scattered; 2600 grit grains (`0.0007 + rand^3*0.0018`), colours from a 7-entry palette `[[0.46,0.4,0.31],[0.44,0.38,0.3],[0.33,0.33,0.31],[0.3,0.29,0.27],[0.34,0.33,0.3],[0.4,0.25,0.16],[0.6,0.58,0.54]]` with per-instance colour via `setColorAt`.

### 8.3 Driftwood (1640-1750)

A tube along a `CatmullRomCurve3(..., 'centripetal')`: `NS = max(14, round(len/0.004))` rings of `M = 24` verts. Per vertex: radius `rad(t) = max(lerp(r0, r1, t^0.8), min(0.005, r1)) * (1 + 0.2*(fbm(t*len*22 + seed, seed, 3) - 0.45)) * (taper ? 1 - 0.3*smooth(0.88,1,t) : 1) * (flare ? 1 + 0.75*(1 - smooth(0, 0.14, t)) : 1)`; cross-section ellipse `ell = 1 + flat*cos(2*(a - fa))` (flat 0.12 to 0.3, turning along the branch), fluting `ridge = |sin(a*6 + t*len*7 + 3*fbm3(...))|`, `bump = ell * (1 + 0.14*(fbm3(...) - 0.5) + 0.17*(ridge - 0.6) - 0.05*(1 - ridge)^8)`, knots `3 + floor(len*18)` per branch swelling by `1 + kh*exp(-((t - kt)*len/0.012)^2)*max(0, cos(a - ka))^3`. Colours per vertex: bleached tops (`top = smooth(0.25, 0.95, n.y)`), green biofilm, dark undersides `(1 - 0.4*under)`, dark grooves. Caps at both ends (the broken end pushed in). UV `(j/M, t*len*8)`. Branch list and radii, exact:

```
trunk [[-0.555,0.04,-0.175],[-0.49,0.085,-0.135],[-0.4,0.145,-0.075],[-0.29,0.168,-0.005],[-0.2,0.148,0.045],[-0.13,0.112,0.07]]  r0 0.032 r1 0.013 seed 1.3
bA    [[-0.42,0.13,-0.09],[-0.385,0.21,-0.125],[-0.35,0.29,-0.155],[-0.29,0.355,-0.15],[-0.25,0.375,-0.13]] 0.015 -> 0.005 seed 4.1 flare
bB    [[-0.315,0.165,-0.02],[-0.285,0.225,0.015],[-0.245,0.275,0.05],[-0.22,0.29,0.075]] 0.012 -> 0.004 seed 7.7
+ four more branches and 12 twigs
```

The branch's real reach per 16 segments goes into `OBST` for fish avoidance. Moss tufts: crossed cards (5 per spot) at points where `n.y > 0.75` on wood and `v.y > 0.55` on rocks, `alphaTest 0.35`, sway like plants.

### 8.4 Rocks (1752-1865)

`IcosahedronGeometry(1, detail)` detail 6 (size > 0.06) or 5, `mergeVertices` after deleting uv and normal (smooth normals). Vertex displacement:

```js
low = 1 + 0.5*(fbm3(v*1.1 + seed, 4) - 0.5);                 // broad shape
ridged = 1 - |fbm3(v*4 + seed, 3)*2 - 1|;                    // weathered seams
r = low + 0.07*(ridged - 0.6) + 0.035*(fbm3(v*12, 3) - 0.5) + 0.012*(fbm3(v*40, 2) - 0.5);
for 5 split planes (n, d = 0.6 + rand*0.24): if (q.dot(n) > d) q -= n*(h - d)*0.88      // flat broken faces
q.y = max(q.y*sy, -0.3*sy)                                    // flat sunk underside
```

Vertex colours: base kind (granite `[0.34,0.33,0.31]`, limestone `[0.5,0.44,0.34]`, sandstone `[0.5,0.35,0.25]`) warmed by strata `0.5 + 0.5 sin(q.y*16 + fbm*6)`, algae film on top `[0.2, 0.24, 0.13]`, lichen `[0.52,0.52,0.44]`, crevice darkening `1 - 0.55*cav` and dark undersides. Stones: `rock(x, z, size, squash, seed, rot)`: `(0.275+XL, -0.03, 0.085, 0.72, 3.1, 0.4)`, `(0.355+XL, -0.125, 0.07, 0.95, 5.4, 1.9)`, `(0.195+XL, 0.085, 0.048, 0.8, 8.2, 2.7)`, `(0.345+XL, 0.085, 0.055, 0.7, 1.7, 0.9)`, `(0.215+XL, -0.135, 0.042, 0.85, 6.3, 3.6)`, `(-0.31-XL, 0.15, 0.036, 0.75, 9.9, 1.2)`, `(-0.365-XL, 0.115, 0.025, 0.8, 2.6, 0.3)`. Contact decals under each stone and log (`contact(x, z, r, a)`): a draped plane (8x8) with `y = sandY + 0.0006`, dark `#1a140c`, alpha texture radial, `polygonOffset -2`.

### 8.5 Plants (1921-2425)

All plants are authored as ONE merged mesh per type, with per-vertex attributes that feed a single sway shader:

* `aH` (0 at the root to 1 at the tip, height along the blade), `aPhase` (random per blade/clump), `aAmp` (amplitude, 1 eelgrass, 0.55 sword, 0.35 sagittaria, 0.2 ludwigia, 0.8 hornwort, 0.25 moss), `aRoot` (xz of the root, for coherent waves and for the push direction), `aSize` (leaf width and length in metres, for the specks), `aNode` (ludwigia only: node position + flag for night folding).

Eelgrass (Vallisneria, `eelBlade`, 2065-2096): 22 segments x 3 vertices (L, middle, R) so the ribbon is cupped; path `off = lean*s^2*0.09 + wave*sin(s*PI*wf)`, `y = base + s*H*(1 - 0.12*|lean|*s)` clamped to `water - 0.012` (the blade lies over at the surface), width taper `W*(s < 0.04 ? 0.6 + 10s : s > 0.93 ? sqrt((1-s)/0.07)*0.9 + 0.05 : 1)`, cup `w*0.22`, twist `(rand-0.5)*2.4` along the length. Colours: young `[0.3,0.52,0.16]`, mature `[0.19,0.38,0.11]`, old `[0.46,0.44,0.15]` mixed by age, crown pale `[0.58,0.6,0.42]`, AO `lerp(0.42, 1, smooth(0, 0.3, s))`. Blade params: height `(0.16 + rand*0.26)*hScale`, width `0.0042 + rand*0.0035`, a clump 7 to 10 blades. Valley layout (`LAYOUT === 'valley'`, 2138-2154): left bank `bank(28, -0.15, -0.44, -0.17, -0.03, 1.0, 1.5, 7)` (28 clumps rising to the corner), valley floor `bank(5, -0.13, 0.02, -0.205, -0.19, 0.4, 0.34, 4)`, right bank `bank(20, 0.05, 0.43, -0.2, -0.1, 0.8, 1.25, 6)`, 6 clumps by the left glass, 2 by the right.

Amazon sword (`leaf()`, 24 segments x 9 across): rosette of 14, 11, 9 leaves; each a broad blade `bw = pow(sin(PI*min(1, bs*0.95+0.05)), 0.8)*(1 - 0.2bs)` on a thin stalk (first 32 percent), cupped `0.32*edge^2 - 0.06 + ...`, rippled margin, length `(0.1 + rand*0.07)*scale`, half width `0.017*scale`, young inner leaves lighter and more upright (`rise 2.2` vs 1.25). Java fern on the driftwood, ludwigia (stems of `8 + floor(H*30)` nodes with a pair of leaves at 90 degrees alternating, colours blend green to wine red toward the top, folds at night via `uFold`), dwarf sagittaria lawns (rosettes of 6 to 11 strap blades `seg 14`, blade width `0.0026 + rand*0.0012`, keeled), hornwort (stems with whorls every 7.5 mm of 7 to 9 forked needle leaves), 26x2 fallen leaves and 14 twigs.

Sway shader (lines 1960-2031, the key plant technique): the vertex program injected into `begin_vertex` of a `MeshStandardMaterial`:

```glsl
float fb = fract(sin(aPhase*12.9898 + aRoot.x*78.233)*43758.5453), stiff = 0.82 + 0.36*fb;
float gust = 0.72 + 0.16*sin(uTime*0.09 + 1.3) + 0.12*sin(uTime*0.23 - aRoot.x*2.4 + aRoot.y*1.7);
float wv = sin(uTime*0.55 - aRoot.x*5.0 - aH*1.8 + aPhase*0.5)
         + 0.3*sin(uTime*(1.05 + 0.2*fb) - aRoot.x*7.0 - aH*3.2 + aPhase);
transformed.x += (0.03*gust + 0.019*wv) * hh * aH * aAmp * stiff + sin(uTime*(1.5 + 0.9*fb) + aPhase*1.7) * 0.0035 * sw;   // sw = aH*aH*aAmp, hh = max(worldY - 0.02, 0)
transformed.z += (0.008*sin(uTime*0.37 - aRoot.x*3.0 + aPhase*0.4) + 0.003*sin(uTime*(0.83 + 0.3*fb) + aPhase*2.3)) * hh * aH * aAmp * stiff;
```

A steady lean along the tank (the filter current, +x) scaled by `gust`, a travelling swell (phase offset by root x so neighbouring blades move together, and by `aH` so the motion runs up each blade), a faster flutter, per blade stiffness. Then fish push: a body is a capsule (snout A, tail T, radius R0); `bassPush(w0, A, T, R0)` projects the vertex onto the capsule axis, pushes along the direction from the capsule to the blade root `aRoot`: `a = clamp((R - along)/R, 0, 1)`, `amt = R*a*a*(3 - 2a)`, weighted by height difference (`wy = d.y < 0 ? 1 - smooth(0.02, 0.09, -d.y) : 1 - smooth(0.08, 0.22, d.y)`), lateral falloff `1 - smooth(R*0.7, R*1.2, lat)`, and root fade `smooth(0, 0.55, aH)`. 5 big bodies x 9 time slots (now plus 8 samples 0.09 s apart over 0.7 s, set by `PUSH`) give spring-back: choose the slot with the strongest push, `best = p*exp(-age/0.28)*cos(age*5.0)` (an overshoot wobble). 16 small fish push lighter (`sp * 0.75`, only the strongest one). The sum is capped at `lim = min(0.75*hh, 0.05)` and the vertex drops `hh - sqrt(hh^2 - pl^2)` so the blade bends rather than stretches; `pd.y *= 0.6` (less motion toward the front glass); final x,z clamped inside the glass.

Floating plants (frogbit, 8242-8355): 7 rosettes of 4 to 6 leaves (`leafGeo`: 36 x 6 domed disc with a notch) on the surface at `water - 0.003`, glossy upper (`roughness 0.28`), emissive-green underside `FLOAT_UNDER` (BackSide, `emissive #3c6a22`, intensity `0.24*clamp(sun/3.2, 0, 1.2)`), hanging root tufts (`taperTube`), circulate along the front/back (`fx = -z/0.2*0.0045 + 0.0012 sin(0.05 t + ph)`, `fz = x/0.55*0.002 + ...`), repel each other, rock `0.03*sin(1.3t + ph)`, roots trail by `clamp(v*40, ±0.3)`. Their leaf discs are written into `LEAFU` (up to 40 `(x, z, r, 1)`) so the caustic shader shades out the light beneath them.

### 8.6 Equipment

* Glass panes (1291-1325): thin planes with a Fresnel alpha patch (see 10), edge bars `T = 0.006` `MeshStandardMaterial({ color '#5aa894', transparent, opacity 0.55, roughness 0.15, emissive '#0b2620', envMapIntensity 1.2 })`, black silicone cylinders `r 0.0038` in the 4 corners `#151b1b` opacity 0.85, waterline additive strips (`#e6fff6`, opacity 0.32, `AdditiveBlending`, height 0.0025 at `y = water`), base box `#1b1714` roughness 0.7.
* LED lamp (1326-1333): aluminium housing `BoxGeometry(w*0.92, 0.012, 0.08)` `#2a3033` metalness 0.85 roughness 0.32, diffuser plane `MeshBasicMaterial(color (2.4, 2.35, 2.2))` (HDR emissive that blooms), two brackets. Hidden when the camera is in the water.
* Airstone (8290-8297): grey cylinder half sunk plus a translucent air line; 90 instanced bubbles with spawn rate 22/s, radius `0.0006 + rand^3*0.0022`, rise `v = 0.15 + r*60 + rand*0.03`, wobble `x += sin(t*17 + ph)*w*(0.4 + r*300)`, `w = 0.0015 + h*0.012`, squashed (`y *= 0.75 if r > 0.0015`).
* Filter return bubbles (6374-6409, "BUBBLES"): instanced 90, fine stream pushed down then rising, large bubble from an airstone every 0.8 to 3 s, bubbles rest at the surface as a flattened dome for 0.1 to 0.35 s (0.4 to 1.3 s if large) then pop.

## 9. Water and light

### 9.1 Fog and depth tint

`scene.fog = new THREE.FogExp2(WATER, 0.8)`. `WATER` is lerped by time of day (`water` column of `DAYKEYS`), by 55 percent toward `#1c2729` in a storm. Exponential squared fog density 0.8: transmittance `exp(-(0.8*d)^2)`, so at 0.5 m 85 percent remains, at 1.0 m 53 percent, at 1.5 m 24 percent: only the look through the whole tank is hazy. `scene.fog.density` is scaled every frame by the share of the camera-to-target ray that is actually inside the tank water (`clamp(tOut/dist, 0.25, 1)`), so a camera outside the glass does not see fog on the air path. The fog colour is also modulated by world-space height (fog_pars/fog_vertex/fog_fragment chunk patches, 956-960):

```glsl
mix( gl_FragColor.rgb, fogColor * mix( vec3( 0.55, 0.66, 0.74 ), vec3( 1.25, 1.2, 1.1 ), smoothstep( 0.0, 0.42, vFogY ) ), fogFactor )
```

so the haze is dark and blue near the sand (x0.55, 0.66, 0.74) and bright and warm just under the surface (x1.25, 1.2, 1.1).

### 9.2 Environment lighting (963-977)

`PMREMGenerator.fromScene(env, 0.02)` of a tiny scene: a 5 m sphere (64 x 32) with vertex colours (`top (0.55,0.72,0.7)`, `mid (0.06,0.16,0.16)`, `low (0.22,0.18,0.12)`; above the equator `mid.lerp(top, y^1.6)`, below `mid.lerp(low, (-y)^0.8)`), a `MeshBasicMaterial` lamp bar `BoxGeometry(6, 0.25, 1.2)` at y = 4.4 with colour `(9, 8.6, 8)` (HDR). That gives the fish a bright overhead reflection, teal water around and warm sand below. `envMapIntensity` of every material is multiplied by the time of day `env` column (revisited once per second, `userData.env0` stores the original).

### 9.3 Lights (1044-1053, updateDay 7299-7340)

```js
sun   DirectionalLight('#fff6e6', 3.2) at (0.12, 1.3, 0.18), castShadow, shadow cam left -0.65 right 0.65 top 0.3 bottom -0.3 near 0.5 far 2.2, bias -0.0004, normalBias 0.002
hemi  HemisphereLight('#9fd0c4', '#5a4a30', 0.9)
rim   DirectionalLight('#bfe6ff', 1.1) at (-0.6, 0.5, -0.9)     // cool rim from behind
```

Per frame values come from interpolated `DAYKEYS` (9.8). Storm factor `sk = max(storm, cloud gloom)`: `sun.intensity = sunI*(1 - 0.72 sk)*moonK*cloudShade`, `hemi = hemiI*(1 - 0.45 sk)*lerp(1, moonK, 0.6) + flash*0.5`, `rim = rimI*(1 - 0.4 sk)`, `sun.color = sunC lerped 30*sk toward 5*stormGrey`. `moonK = lerp(1, lerp(0.5, 1.35, moonLit), night)` (a full moon makes nights brighter). Night: 3 SpotLights `('#cfdcff', 0, 0.9, 0.5, 1, 2)` follow each big fish from above the glass (`y >= water + 0.06`, `z + 0.14`), `intensity = 0.2*night`, so the fish stays readable. Lightning: `flashLight DirectionalLight('#dde6ff')` intensity `flash*4.5` with pulses.

The shadow floor patch (427-435), applied to the lit shader chunk via `.replace` on `lights_fragment_begin`: for a material that defines `SHADOW_FLOOR`, the directional shadow term becomes `shadow*(1 - SHADOW_FLOOR) + SHADOW_FLOOR`. Fish skin uses `SHADOW_FLOOR: '0.45'`: under water, scattered light means a shadow is never black. (In SceneKit: lower the shadow opacity via `shadowColor` alpha 0.55 or equivalent.)

### 9.4 Caustics (1055-1137), exact

Procedural 2D animated pattern (the well-known "tileable water caustic" shader), evaluated per fragment in world space and added into `reflectedLight.directDiffuse`. Applied to EVERY material that calls `withCaustics(mat, strength, extra)`: sand 0.95, wood 0.7, rocks 0.85, plants 0.6, skin 0.75, shell/snails 0.5 to 0.6.

```glsl
float causticAt(vec2 uv, float time){
  vec2 p = mod(uv * 6.28318, 6.28318) - 250.0;
  vec2 i = p; float c = 1.0; float inten = 0.005;
  for (int n = 0; n < 4; n++) {
    float t = time * (1.0 - (3.5 / float(n + 1)));
    i = p + vec2(cos(t - i.x) + sin(t + i.y), sin(t - i.y) + cos(t + i.x));
    c += 1.0 / length(vec2(p.x / (sin(i.x + t) / inten), p.y / (cos(i.y + t) / inten)));
  }
  c /= 4.0; c = 1.17 - pow(c, 1.4);
  return clamp(pow(abs(c), 8.0), 0.0, 2.0);
}
```

Application after `lights_fragment_end`:

```glsl
vec3 wN = inverseTransformDirection(normal, viewMatrix);
float up = smoothstep(-0.1, 0.8, wN.y);                                  // only upward-facing surfaces
float depth = clamp((0.420 - vWPos.y) * 2.5, 0.0, 1.0);
float cl = cloudShade(vWPos); float ds = dimpleShade(vWPos, up);
reflectedLight.directDiffuse *= cl * ds; reflectedLight.indirectDiffuse *= mix(1.0, ds, 0.35);
float cz = causticAt(vWPos.xz * 7.0 + vec2(vWPos.y * 0.6), uTime * 0.55) * leafShade(vWPos) * cl * ds;
reflectedLight.directDiffuse += diffuseColor.rgb * cz * uCaustic * up * STRENGTH * (1.0 - 0.4 * depth);
```

So: world xz scaled by 7 (a tile is 1/7 m = 14 cm in uv space, wrapped by `mod(uv*2PI, 2PI)`), shifted by `y*0.6` so the pattern slants with depth, time scale 0.55. `uCaustic` per time of day (`caus` column, `*(1 - 0.65*storm)`). Caustic light tints with the surface albedo and is cut by 40 percent at the bottom. `leafShade`: for each of up to 40 floating-leaf discs, project from the fragment up along the sun direction `vec2(0.092, 0.138) * (0.420 - y)` to the surface and cut caustics where a leaf disc covers (`k *= 1 - 0.9*(1 - smoothstep(r - soft, r + soft, dist))`, `soft = 0.004 + 0.02*(0.420 - y)`). `dimpleShade`: 24 surface dimples (water strider feet) drawn as a dark disc ringed by a brighter band. `cloudShade`: two noise octaves of `cNoise` scrolled by `uCloud.xy`, `1 - strength*smoothstep(1 - cover - 0.2, 1 - cover + 0.25, n)`. These last three are decorative extras.

`withCaustics` itself: a `mat.onBeforeCompile` that injects `varying vec3 vWPos` (world position computed in `project_vertex`), the uniforms and the GLSL above, plus an optional `extra` for per-material hooks (vertex deformation, `mapFrag` replacing the texture lookup, extra lighting). `customProgramCacheKey = 'caustic' + strength + extraKey`.

### 9.5 Light shafts

Two systems:

1. Cards (1459-1495, 9082-9088): 22 additive vertical planes `PlaneGeometry(w, h).translate(0, -h/2, 0)` hanging from the surface (`w = 0.03 + rand*0.1`, `h = water - 0.02`), always `lookAt` the camera's xz (cylindrical billboards), `rotateZ(tilt + sin(0.21 t + seed)*0.03)`. Shader: `a = texture(rayTex, uv).a * opacity`, `gl_FragColor = vec4(uCol * a * mix(0.15, 1.0, lit), 1.0)` additive, with `uCol = #e8f6ec`. `lit` is 4 shadow-map taps (offset 0.0015) so leaves and fish cut notches in the beam; `clear` thins the beam around each fish capsule (`smoothstep(0.012, 0.045, segDist - 0.025)`) so the flat card never cuts a fish in half. Opacity per card: `1.5*rayK*base*near*(0.55 + 0.45*sin(0.45t + seed)^2)*(0.85 + 0.15*sin(2.7t + 3 seed))`, where `base = 0.032 + rand*0.045`, `near = smooth(0.1, 0.32, horizontal distance to camera)` (a shaft beside the lens fades), `rayK` the time-of-day `ray` column x `(1 - 0.9*storm)`. All cards hidden from the AO pass.
2. Volumetric post pass `VOLUME` (6470-6528): ray-march in the tank AABB with the sun shadow map and animated beam noise; currently disabled by default ("it hazed long views"); `?shafts=1` enables. Included here for completeness: steps 14/22/28 by quality, `beam = smoothstep(0.12, 0.5, vn(q*11 + ...) * vn(q*23 - ...))`, `acc += lit*beam*exp(-depth*2.2)`, `k = 0.3*(1 - exp(-acc/steps*(t1 - t0)*2.5))`, `col += #cfeee2 * k`.

### 9.6 Water surface (1335-1438)

A `ShaderMaterial` plane `PlaneGeometry(1.2, 0.45, 90, 45)`, `transparent`, `depthWrite false`, `DoubleSide`, at y = 0.42. Vertex shader height waves in world xz:

```glsl
float wv(vec2 p) { return sin(p.x*30.0 + uTime*1.6)*0.0012 + cos(p.y*37.0 - uTime*1.3)*0.001
                        + sin((p.x*0.7 + p.y)*55.0 + uTime*2.3)*0.0005 + sin((p.x - p.y*0.6)*83.0 - uTime*3.1)*0.00032; }
// normal by central differences with e = 0.002
```

Fragment (full source in section 10). From below: `win = smoothstep(0.62, 0.8, |dot(V,N)|)` is Snell's window (bright sky `uSky` inside, mirror of the water outside it with `uWater*1.25 + (0.02,0.05,0.05)` and, if `uMirrorOn`, a planar reflection of the tank itself sampled with `uMirror` jittered by `nW.xz*0.3`, mixed 0.78), glints `vec3(0.5,0.6,0.55)*uGlint*smoothstep(0.05, 0.12, slope)*(0.3 + 0.7 win)`, alpha `mix(0.97, 0.62, win)`. From above: Fresnel `pow(1 - c, 3)` between a dull teal and a bright pale colour, alpha `mix(0.28, 0.75, fr)`. Raindrop rings: `ripples(vW.xz, cell, rate)` in a 3x3 neighbourhood of cells with random centre, a ring `r = ph*cell*1.1`, `w = exp(-((r - rr)/(cell*0.05))^2)*(1 - ph)^2`, `sin((r - rr)*220)` gradient added to the normal when `uRain > 0`, cells 0.045 m at 1.3 per s and 0.028 m at 1.9 per s. Fogged with the same `exp(-(fog*d)^2)` and 0.6 mix to `uWater`.

The planar mirror (`MIRROR`, 1402-1438): a camera reflected in the plane `y = 0.42`; render target `HalfFloatType` at 40 percent of the drawing buffer, updated every other frame, only when the camera is under water and QUALITY is not low; the surface is hidden and shadow map auto-update disabled during that render; oblique near-plane clipping so nothing above the water enters; matrix `uMirrorM = bias * proj * view` is passed to sample it.

### 9.7 Particles and bubbles

* Motes (1496-1526): 520 `Points` with a custom shader. Per point `aSize = 0.0005 + rand^3*0.0022`, `aSeed`. Vertex: `z = -mv.z`, `blur = 1 - smoothstep(0.03, 0.12, z)`, `gl_PointSize = clamp(aSize*(1 + blur*3)*uPx/max(z, 0.01), 1.2, 40.0)` (`uPx` = pixels per metre at 1 m), `vA = (0.35 + 0.65*aSeed)*(1 - blur*0.75)*(1 - smoothstep(0.7, 1.5, z))*(0.6 + 0.6*smoothstep(0.1, 0.4, position.y))`. Fragment: round soft sprite, `a = mix(pow(1 - d, 1.6), 1 - smoothstep(0.6, 1.0, d), vSoft*0.7)`, colour `(0.86, 0.92, 0.88)`, opacity `0.55*(0.35 + 0.65*wall)` (0.45 initially). CPU motion (9101-9119): random velocity `+-0.002` m/s, `sin(0.3 t + i + c)*0.0015` wander, a current `0.006*gust*lerp(-0.45, 1, smooth(0.08, 0.3, y))` along x (returns the other way low down), a wake pull around each swimming fish (capsule radius 6 cm: `w = (1 - r/0.06)*0.5*dt`, adds the fish velocity), wrap at the surface and floor.
* Sediment (1528-1563): 320 point sprites in a ring buffer `(next = (next+1) % n)`; emitted by `kickSand(x, z, n, power)` with random direction, velocity `power*(0.3 to 1.0)` horizontally and `power*(0.25 to 0.85)` up, life 1; update: `drag = exp(-dt*1.6)`, gravity `-0.012`, floor clamp via `sandY`, `life -= dt/3.5`; shader size `(2 + 6*(1 - life))*300*0.004/-mv.z`, colour `(0.74, 0.68, 0.55)`, alpha `life*0.75*(1 - 2d)^1.5`. Triggered when a tail within 7.5 cm of the sand beats at over 0.16 m/s: `n = ceil((speed - 0.16)*dt*900*(1 - gap/0.075))`.
* Scale flakes (3860-3898): 90 instanced `CircleGeometry(0.0015, 9)` squashed 0.78, material `metalness 0.95, roughness 0.18, color #dfe5e8, emissive #1a2024, envMapIntensity 1.6, transparent 0.9`; drag `exp(-dt*3.5)`, sink `-0.007 m/s`, side-to-side `sin(2.4t + ph)*0.004`, tumble with angular velocity decaying `exp(-dt*0.4)`, rest flat on the sand, life 7 to 13 s, shrink in the last 1.5 s.

### 9.8 Time-of-day keys (7120-7133, 7174-7186)

Columns: `[hour, sunI, sunColor, hemiI, hemiColor, rimI, waterColor, caustic, rays, LED rgb, envReflections, backWall, skySeenFromBelow(rgb), sound, night, feed]`.

```
[0,    1.0, '#7f9fe8', 0.3,  '#5c78a8', 0.45, '#0b1e27', 0.28, 0,    [0.12,0.2,0.55], 0.3,  0.4,  [0.08,0.12,0.2],  0.55, 1,    0.15]
[5,    1.0, '#7f9fe8', 0.3,  '#5c78a8', 0.45, '#0b1e27', 0.28, 0,    [0.12,0.2,0.55], 0.3,  0.4,  [0.08,0.12,0.2],  0.55, 1,    0.3 ]
[6.2,  1.5, '#ffaa6a', 0.45, '#c8a890', 0.5,  '#1d2b29', 0.55, 0.55, [1.2,0.68,0.34], 0.5,  0.65, [0.6,0.46,0.34],  0.8,  0.3,  1   ]
[7.6,  3.6, '#fff6e6', 1.15, '#a8dccf', 1.15, '#22463f', 1.3,  1.2,  [2.6,2.55,2.4],  1.1,  1.2,  [0.58,0.74,0.7],  1,    0,    0.35]
[12,   3.8, '#fffaf0', 1.2,  '#acdfd2', 1.15, '#264c44', 1.4,  1.25, [2.7,2.65,2.5],  1.15, 1.25, [0.62,0.78,0.74], 1,    0,    0.1 ]
[16.6, 3.6, '#fff4e2', 1.15, '#a8dccf', 1.15, '#22463f', 1.3,  1.2,  [2.6,2.55,2.4],  1.1,  1.2,  [0.58,0.74,0.7],  1,    0,    0.35]
[17.4, 3.0, '#ffcf8c', 0.95, '#c9bf98', 0.95, '#243e33', 1.15, 1.15, [2.5,1.95,1.25], 0.95, 1.05, [0.68,0.62,0.46], 0.95, 0,    0.75]
[18.2, 2.3, '#ff9f55', 0.5,  '#d8a880', 0.6,  '#22291f', 0.75, 0.9,  [2.2,1.15,0.5],  0.6,  0.75, [0.72,0.48,0.28], 0.9,  0.15, 1   ]
[19.6, 1.1, '#8ea2d8', 0.32, '#6880a8', 0.45, '#0f2027', 0.4,  0.15, [0.3,0.35,0.7],  0.38, 0.5,  [0.16,0.2,0.3],   0.7,  0.75, 0.6 ]
[21,   1.0, '#7f9fe8', 0.3,  '#5c78a8', 0.45, '#0b1e27', 0.28, 0,    [0.12,0.2,0.55], 0.3,  0.4,  [0.08,0.12,0.2],  0.55, 1,    0.15]
[24,   same as 0]
```

`dayAt(h)` blends the two keys around `h` with `t = smooth(0, 1, (h - a.h)/(b.h - a.h))` (colours and vectors by `lerp`), and the current state eases toward the target with `k = 1 - exp(-realDt/1.2)`. `sunHour(h)` stretches the real clock onto the key hours using real sunrise `R` and sunset `S` for the location: `[[0,0],[R-1.1,5.1],[R,6.6],[R+1.2,7.6],[S-2.3,16.6],[S-1.1,17.4],[S,18.3],[S+1.1,19.6],[S+2.4,21],[24,24]]`. Labels: Dawn 5 to 7.6, Day 7.6 to 17, Dusk 17 to 19.8, else Night. `dusk = smooth(16.6, 17.6, kh)*(1 - smooth(19.3, 20.2, kh))`. Sunrise/sunset by the standard solar equation for lat 32.84, lon -95.56 (7152-7161); moon phase from the 29.53058-day synodic month (7162-7167). `?hour=21` fixes the hour; `?daylen=4` runs a day in 4 minutes. Other time-of-day effects: Ludwigia leaves fold at night (`uFold = smooth(0.15, 0.75, night)`), the floating-leaf underside glow follows the sun intensity, the back wall brightness uses the `wall` column, particles opacity, the surface sky (Snell's window) colour, the LED lamp colour, and the colour grade (`uNight`).

### 9.9 Weather hooks

* Storm (7203-7258): phases `in` (45 s ramp `smooth(0, 45, t)*peak`), `on` (length 180 to 360 s, 900 for a real one), `out` (60 s fade). About 2 per day (1 in 0.0035 checked each minute, between hours 13 and 23, min 3600 s apart). Effects: sun x `(1 - 0.72k)`, hemi `(1 - 0.45k)`, fog colour toward `#1c2729` by `0.55k`, caustics `(1 - 0.65k)`, rays `(1 - 0.9k)`, `surfaceU.uRain = k` (ripples), rain streaks (280 `LineSegments` of 2.8 cm falling at 2.3 m/s from `water + 0.4`, opacity `0.3k`), lightning pulses every 8 to 32 s with 2 to 3 flickers `decay 0.16 s` and delayed thunder. Fish feed more in a storm (`feed = max(.., 0.85*k)`).
* Real weather (7260-7298): polls Open-Meteo every 10 min; rain code 51 to 67 or 80 to 82 triggers peak 0.45 rain, thunder code >= 95 triggers full storm; cloud cover gives `gloom = clamp(cloud/100, 0, 1)*0.3 + fog 0.15 + rain 0.08`; temperature sets activity `WX.act`: `< 18 C: lerp(0.55, 1, smooth(8, 18, T))`, `> 31 C: lerp(1, 0.8, smooth(31, 38, T))`.
* Cloud shadows drift across (`uCloud`), moonlight tinting in the grade.

### 9.10 Post-processing chain (6411-6585, 9155-9165)

`EffectComposer` with an MSAA half-float target `WebGLRenderTarget(1, 1, { type: HalfFloatType, samples: 4 })`. Pass order:

1. `RenderPass`.
2. `GTAOPass(scene, camera)`: `updateGtaoMaterial({ radius: 0.035, distanceExponent: 1.4, thickness: 0.02, scale: 1.2, samples: aoLite ? 8 : 16 })`, `updatePdMaterial({ lumaPhi: 10, depthPhi: 2, normalPhi: 3, radius: aoLite ? 4 : 6, rings: 2, samples: aoLite ? 8 : 16 })`, `blendIntensity 0.85`. See-through meshes (moss cards, shaft sheets, glass, surface, bubbles, fins: anything transparent or alpha tested) are hidden during its render (list refreshed every 150 frames).
3. `TrailPass` (custom motion blur): while a bass strikes (`state === 'strike' || strikeT in [0, 0.2)`), `k` eases to 0.28 (`dt*30` in, `dt*8` out), output `mix(new, old, k)`, cut (no blend) when the camera moved more than 0.03 m.
4. `BokehPass(scene, camera, { focus: 0.5, aperture: 0.012, maxblur: 0.0045 })`: per frame `focus = distance(camera, fish head)`, `aperture = 0.012 * clamp(0.45/fd, 0.12, 1)` (x0.45 in a two-shot).
5. Volume shafts `ShaderPass` (disabled).
6. `sanitize` pass (NaN/Inf/over-bright fix: neighbours averaged; `min(max(c, 0), 48)`; alpha forced to 1).
7. `UnrealBloomPass(Vector2, 0.27, 0.5, 0.82)` (strength, radius, threshold).
8. `grade` ShaderPass (full source in section 10): chromatic fringe, teal shadows warm highlights, contrast, saturation 1.08, moonlight desaturate-to-blue, vignette, film grain (0.012 on a page, 0 in stream mode).
9. `OutputPass` (tone mapping ACES, exposure 1.05, sRGB).

A NaN guard is also patched into every built-in material (`dithering_fragment`): `if (any(isnan(gl_FragColor)) || any(isinf(gl_FragColor))) gl_FragColor = vec4(0.06, 0.07, 0.06, 1.0)`.

Shadows: `PCFSoftShadowMap`, one directional light `sun`. Fins and moss cards do not cast shadows. Skin uses SHADOW_FLOOR.

## 10. Materials and shaders

### 10.1 Standard/Physical materials list

| Name | Type | Parameters | Hooks |
|---|---|---|---|
| Bass skin | MeshPhysicalMaterial | see 4.1 | `withCaustics 0.75` |
| Bass gill flap | MeshPhysicalMaterial (`makeSkinMat(FrontSide)`, then overridden) | same skin maps and roughnessMap/clearcoatMap/clearcoatNormalMap, then `clearcoat = 0.15, sheen = 0, roughness = 0.55` (the `flap` branch of `makeSkinMat` only applies to non-FrontSide calls) | `withCaustics 0.75` |
| Bass mouth interior | MeshStandardMaterial | `vertexColors, side BackSide, roughness 0.65, envMapIntensity 0.15` | |
| Tongue | MeshStandardMaterial | `vertexColors, roughness 0.45, DoubleSide, envMapIntensity 0.3` | |
| Gill arches inside mouth | MeshStandardMaterial | `map archTex, roughness 0.5, envMapIntensity 0.3` | |
| Gill filaments | MeshStandardMaterial | `vertexColors, roughness 0.36, DoubleSide, envMapIntensity 0.5` | |
| Gill lining | MeshStandardMaterial | `color #1c0507, roughness 0.7, DoubleSide, envMapIntensity 0.2` | |
| Bass eye | MeshPhysicalMaterial | `vertexColors, roughness 0.28, clearcoat 1, clearcoatRoughness 0.02, envMapIntensity 1.4` | |
| Fins | MeshStandardMaterial | `map, emissiveMap, emissive white 0.16, transparent, DoubleSide, depthWrite false, roughness 0.55, alphaTest 0.01, envMapIntensity 0.3` (small fish: `roughness 0.5, envMapIntensity 0.4`, no emissive) | `backlit(0.8)` |
| Shad skin | MeshPhysicalMaterial | `roughness 0.26, metalness 0.6, clearcoat 0.45, clearcoatRoughness 0.2, iridescence 0.55, IOR 1.33, thickness [240,520], envMapIntensity 1.15, DoubleSide, bumpScale 0.55, SHADOW_FLOOR 0.45` | |
| Bluegill skin | MeshPhysicalMaterial | `roughness 0.4, metalness 0.12, clearcoat 0.5, clearcoatRoughness 0.2, iridescence 0.3, thickness [300,600], envMapIntensity 0.75, bumpScale 0.7` | |
| Longear | | `roughness 0.3, metalness 0.15, clearcoat 0.65, clearcoatRoughness 0.12, iridescence 0.45, thickness [300,620], envMapIntensity 1.0` | |
| Small fish eye | MeshPhysicalMaterial | `vertexColors, roughness 0.3, metalness 0.12, clearcoat 1, clearcoatRoughness 0.04, envMapIntensity 0.45` | |
| Shad whip filament | MeshStandardMaterial | `color #6f7d84, transparent, opacity 0.8, DoubleSide, roughness 0.5` | |
| Sand | MeshStandardMaterial | `map, bumpMap, bumpScale 0.8, vertexColors, roughness 0.95, envMapIntensity 0.4` | `withCaustics 0.95` plus two-scale map mix |
| Sand cut face | MeshStandardMaterial | `map, vertexColors, roughness 0.95, envMapIntensity 0.3, DoubleSide` | |
| Driftwood | MeshStandardMaterial | `map, bumpMap, bumpScale 4, roughnessMap, vertexColors, roughness 1, envMapIntensity 0.25` | `withCaustics 0.7` |
| Rock | MeshStandardMaterial | `vertexColors, roughness 0.82, map, bumpMap = map, bumpScale 0.8, envMapIntensity 0.45` | `withCaustics 0.85` triplanar |
| Gravel | MeshStandardMaterial | `roughness 0.86, envMapIntensity 0.25, vertexColors` (instance colour) | |
| Plants (all) | MeshStandardMaterial | `map, vertexColors, DoubleSide, roughness 0.42 to 0.78 (eel 0.42, sword 0.45, lud 0.78, fern 0.5, moss 0.7, sag 0.45, horn 0.55), envMapIntensity 0.4, alphaTest (moss 0.35)` | `withCaustics 0.6` plus sway/push vertex shader, speck fragment, translucency |
| Fallen leaves | MeshStandardMaterial | `map, bumpMap, bumpScale 1.2, alphaTest 0.5, DoubleSide, roughness 0.82, envMapIntensity 0.25` | |
| Twigs | MeshStandardMaterial | `map bark, color #c9b8a2, roughness 0.92, envMapIntensity 0.3` | |
| Floating leaf top / underside / roots | MeshStandardMaterial | top `roughness 0.28, envMapIntensity 0.9, shadowSide DoubleSide`; under `color #34482a, emissive #3c6a22 (0.24 scaled), BackSide, roughness 0.7`; roots `color #aaa28a, transparent 0.72, roughness 0.75` | |
| Glass (front) | MeshPhysicalMaterial | `color #d6ece6, transparent, opacity 0.05, roughness 0.03, envMapIntensity 2, DoubleSide, depthWrite false` plus Fresnel alpha | see 10.2 |
| End panes | same | `color #3e6a63, envMapIntensity 0.12, specularColor #4f8078, specularIntensity 0.45` | |
| Glass edges | MeshStandardMaterial | see 8.6 | |
| LED diffuser | MeshBasicMaterial | `color (2.4, 2.35, 2.2), fog false` | |
| Bubbles | MeshStandardMaterial | `color #e8f4f0, roughness 0.05, metalness 0.2, envMapIntensity 1.6, transparent opacity 0.55, depthWrite false`; airstone `#e8fbff roughness 0.04 metalness 0.6 opacity 0.55 envMapIntensity 2.6` | |
| Scale flakes | MeshStandardMaterial | see 9.7 | |
| Shrimp shell, limbs | MeshPhysicalMaterial | see 7.4 | |
| Mussel shell | MeshPhysicalMaterial | `map, bumpMap, bumpScale 1.5, roughness 0.55, clearcoat 0.22, clearcoatRoughness 0.45, envMapIntensity 0.6, DoubleSide` | `withCaustics 0.6` |
| Snail shell | MeshPhysicalMaterial | `roughness 0.35, clearcoat 0.6, clearcoatRoughness 0.25, envMapIntensity 0.6` | `withCaustics 0.6`; body `#6a5a4c opacity 0.92 roughness 0.6` |
| Back wall | MeshBasicMaterial | `map, fog false` | colour by time |
| Contact decals | MeshBasicMaterial | `color #1a140c, alphaMap, transparent, depthWrite false, polygonOffset -2` | |
| Waterline strips | MeshBasicMaterial | additive, see 8.6 | |

### 10.2 Fresnel glass patch (1291-1300)

```glsl
#include <opaque_fragment>
{ float fr = pow(1.0 - abs(dot(normalize(vViewPosition), normal)), 4.0); gl_FragColor.a = mix(0.035, MAXA, fr); }
```

`MAXA` is 0.42 (front) or 0.3 (ends). The front pane swaps its material to the end-pane look when the camera is inside the water (`cam.position.z < TANK.d/2`).

### 10.3 Full ShaderMaterial source (verbatim)

**Water surface vertex shader** (1341-1353):

```glsl
uniform float uTime; varying vec3 vW; varying vec3 vN;
float wv(vec2 p) {
  return sin(p.x * 30.0 + uTime * 1.6) * 0.0012 + cos(p.y * 37.0 - uTime * 1.3) * 0.001
       + sin((p.x * 0.7 + p.y) * 55.0 + uTime * 2.3) * 0.0005 + sin((p.x - p.y * 0.6) * 83.0 - uTime * 3.1) * 0.00032;
}
void main() {
  vec3 p = position; vec2 q = (modelMatrix * vec4(p, 1.0)).xz;
  p.y += wv(q);
  float e = 0.002; vN = normalize(vec3(-(wv(q + vec2(e, 0.0)) - wv(q - vec2(e, 0.0))) / (2.0 * e), 1.0, -(wv(q + vec2(0.0, e)) - wv(q - vec2(0.0, e))) / (2.0 * e)));
  vec4 w = modelMatrix * vec4(p, 1.0); vW = w.xyz;
  gl_Position = projectionMatrix * viewMatrix * w;
}
```

**Water surface fragment shader** (1355-1396):

```glsl
uniform float uFog; uniform vec3 uWater; uniform vec3 uSky; uniform float uGlint; uniform float uRain; uniform float uTime; varying vec3 vW; varying vec3 vN;
uniform sampler2D uMirror; uniform mat4 uMirrorM; uniform float uMirrorOn;
float h21(vec2 p) { return fract(sin(dot(p, vec2(127.1, 311.7))) * 43758.5453); }
vec2 ripples(vec2 p, float cell, float rate) {
  vec2 g = vec2(0.0), id0 = floor(p / cell);
  for (int j = -1; j <= 1; j++) for (int i = -1; i <= 1; i++) {
    vec2 id = id0 + vec2(float(i), float(j)), ctr = (id + 0.2 + 0.6 * vec2(h21(id), h21(id + 7.3))) * cell;
    float ph = fract(uTime * rate + h21(id + 3.1)), on = step(h21(id + floor(uTime * rate + h21(id + 3.1)) * 1.7), uRain);
    vec2 d = p - ctr; float r = length(d), rr = ph * cell * 1.1;
    float w = exp(-pow((r - rr) / (cell * 0.05), 2.0)) * (1.0 - ph) * (1.0 - ph) * on;
    g += d / max(r, 1e-4) * w * sin((r - rr) * 220.0);
  }
  return g;
}
void main() {
  vec3 V = normalize(cameraPosition - vW);
  bool below = cameraPosition.y < vW.y;
  vec2 rg = uRain > 0.001 ? (ripples(vW.xz, 0.045, 1.3) + 0.6 * ripples(vW.xz + 0.37, 0.028, 1.9)) * 0.6 : vec2(0.0);
  vec3 nW = normalize(vN + vec3(rg.x, 0.0, rg.y));
  vec3 N = below ? -nW : nW;
  float c = abs(dot(V, N)), slope = length(nW.xz);
  vec3 col; float a;
  if (below) {
    float win = smoothstep(0.62, 0.8, c);                       // Snell's window: the lit world above
    vec3 refl = uWater * 1.25 + vec3(0.02, 0.05, 0.05);          // beyond it the surface mirrors the water
    if (uMirrorOn > 0.5) {
      vec4 tp = uMirrorM * vec4(vW, 1.0);
      vec3 m = texture2D(uMirror, clamp(tp.xy / tp.w + nW.xz * 0.3, 0.002, 0.998)).rgb;
      refl = mix(refl, m * 0.92 + uWater * 0.12, 0.78);
    }
    col = mix(refl, uSky, win) + vec3(0.5, 0.6, 0.55) * uGlint * smoothstep(0.05, 0.12, slope) * (0.3 + 0.7 * win);
    a = mix(0.97, 0.62, win);
  } else {
    float fr = pow(1.0 - c, 3.0);
    col = mix(vec3(0.45, 0.62, 0.6) * (0.3 + 0.7 * uGlint), vec3(0.85, 0.95, 0.93), fr) + vec3(0.3) * uGlint * smoothstep(0.05, 0.12, slope);
    a = mix(0.28, 0.75, fr);
  }
  float d = length(cameraPosition - vW), f = 1.0 - exp(-uFog * uFog * d * d);
  gl_FragColor = vec4(mix(col, uWater, f * 0.6), a);
  #include <colorspace_fragment>
}
```

Surface uniforms: `uSky (0.5, 0.64, 0.62)` default, `uGlint 1`, `uRain 0`.

**Light shaft card** vertex (1466) and fragment (1467-1490):

```glsl
// vertex
varying vec2 vUv; varying vec3 vW; void main(){ vUv = uv; vec4 w = modelMatrix * vec4(position, 1.0); vW = w.xyz; gl_Position = projectionMatrix * viewMatrix * w; }
// fragment
#include <packing>
uniform sampler2D map; uniform vec3 uCol; uniform float opacity; uniform sampler2D tShadow; uniform mat4 uShadowM; uniform float uOn;
uniform vec3 uPA[45]; uniform vec3 uPB[45]; uniform vec2 uPR[45]; uniform vec3 uSA[16]; uniform vec3 uSB[16]; uniform vec2 uSR[16];
varying vec2 vUv; varying vec3 vW;
float segD(vec3 p, vec3 a, vec3 b) { vec3 ab = b - a; float t = clamp(dot(p - a, ab) / max(dot(ab, ab), 1e-6), 0.0, 1.0); return length(p - a - ab * t); }
void main() {
  float a = texture2D(map, vUv).a * opacity, lit = 1.0;
  float clear = 1.0;
  for (int k = 0; k < 5; k++) { vec2 r = uPR[k * 9]; if (r.y > 0.5) clear = min(clear, smoothstep(0.012, 0.045, segD(vW, uPA[k * 9], uPB[k * 9]) - 0.025)); }
  for (int k = 0; k < 16; k++) { if (uSR[k].y > 0.5) clear = min(clear, smoothstep(0.006, 0.03, segD(vW, uSA[k], uSB[k]) - 0.4 * uSR[k].x)); }
  a *= clear;
  if (uOn > 0.5) {
    vec4 sc = uShadowM * vec4(vW, 1.0); sc.xyz /= sc.w;
    if (sc.x > 0.0 && sc.x < 1.0 && sc.y > 0.0 && sc.y < 1.0 && sc.z < 1.0) {
      vec2 o = vec2(0.0015);
      lit = 0.25 * (step(sc.z - 0.004, unpackRGBAToDepth(texture2D(tShadow, sc.xy + o))) + step(sc.z - 0.004, unpackRGBAToDepth(texture2D(tShadow, sc.xy - o)))
          + step(sc.z - 0.004, unpackRGBAToDepth(texture2D(tShadow, sc.xy + vec2(o.x, -o.y)))) + step(sc.z - 0.004, unpackRGBAToDepth(texture2D(tShadow, sc.xy + vec2(-o.x, o.y)))));
    }
  }
  gl_FragColor = vec4(uCol * a * mix(0.15, 1.0, lit), 1.0);
}
```

(additive blending; `blending: AdditiveBlending, depthWrite false, DoubleSide`.)

**Motes** (1509-1523):

```glsl
// vertex
attribute float aSize; attribute float aSeed; uniform float uPx; varying float vA; varying float vSoft;
void main() {
  vec4 mv = modelViewMatrix * vec4(position, 1.0); float z = -mv.z;
  float blur = 1.0 - smoothstep(0.03, 0.12, z);
  gl_PointSize = clamp(aSize * (1.0 + blur * 3.0) * uPx / max(z, 0.01), 1.2, 40.0);
  vA = (0.35 + 0.65 * aSeed) * (1.0 - blur * 0.75) * (1.0 - smoothstep(0.7, 1.5, z)) * (0.6 + 0.6 * smoothstep(0.1, 0.4, position.y));
  vSoft = blur; gl_Position = projectionMatrix * mv;
}
// fragment
uniform float uOpacity; varying float vA; varying float vSoft;
void main() {
  float d = length(gl_PointCoord - 0.5) * 2.0; if (d > 1.0) discard;
  float a = mix(pow(1.0 - d, 1.6), 1.0 - smoothstep(0.6, 1.0, d), vSoft * 0.7);
  gl_FragColor = vec4(0.86, 0.92, 0.88, uOpacity * vA * a);
}
```

**Sediment** (1534-1541):

```glsl
// vertex
attribute float aLife; varying float vL; void main(){ vL = aLife; vec4 mv = modelViewMatrix * vec4(position, 1.0); gl_PointSize = (2.0 + 6.0 * (1.0 - aLife)) * 300.0 * 0.004 / -mv.z; gl_Position = projectionMatrix * mv; }
// fragment
varying float vL;
void main() { vec2 c = gl_PointCoord - 0.5; float d = length(c); if (vL <= 0.0 || d > 0.5) discard;
  gl_FragColor = vec4(0.74, 0.68, 0.55, vL * 0.75 * pow(1.0 - d * 2.0, 1.5)); }
```

**Trail (motion blur)** (6438-6440): `gl_FragColor = vec4(mix(n.rgb, o.rgb, uK), n.a)` of `tNew` and `tOld`.

**Volume shafts post pass**: full source at lines 6477-6510 (summarised in 9.5; disabled by default).

**Sanitize** (6543-6553) and `BADPIX` helper (6533-6542):

```glsl
bool badPix(vec4 c) { return any(isnan(c)) || any(isinf(c)) || c.r != c.r || c.g != c.g || c.b != c.b || c.r > 6e4 || c.g > 6e4 || c.b > 6e4; }
vec4 fillPix(sampler2D t, vec2 uv, vec2 px) {
  vec4 s = vec4(0.0); float n = 0.0;
  for (int i = 0; i < 8; i++) { float a = float(i) * 0.785398; vec2 o = vec2(cos(a), sin(a)) * px * (i < 4 ? 1.5 : 3.5);
    vec4 q = texture2D(t, uv + o); if (!badPix(q)) { s += q; n += 1.0; } }
  return n > 0.0 ? s / n : vec4(0.0, 0.0, 0.0, 1.0);
}
// sanitize main:
vec4 c = texture2D(tDiffuse, vUv); if (badPix(c)) c = fillPix(tDiffuse, vUv, 1.0 / uRes);
gl_FragColor = vec4(min(max(c.rgb, vec3(0.0)), vec3(48.0)), 1.0);
```

**Colour grade** (6560-6582):

```glsl
uniform sampler2D tDiffuse; uniform float uTime; uniform vec2 uRes; uniform float uGrain; uniform float uNight; varying vec2 vUv;
void main(){
  vec2 c = vUv - 0.5; float r2 = dot(c, c);
  vec2 off = c * r2 * 0.006;                                  // faint lens fringe toward the edges
  vec4 c0 = texture2D(tDiffuse, vUv);
  if (badPix(c0)) { gl_FragColor = vec4(max(fillPix(tDiffuse, vUv, 1.0 / uRes).rgb, 0.0), 1.0); return; }
  vec3 col = vec3(texture2D(tDiffuse, vUv + off).r, c0.g, texture2D(tDiffuse, vUv - off).b);
  if (any(isnan(col))) col = c0.rgb;
  float l = dot(col, vec3(0.2126, 0.7152, 0.0722));
  col = mix(col * vec3(0.9, 1.03, 1.06), col * vec3(1.04, 1.0, 0.94), smoothstep(0.05, 0.7, l));   // teal shadows, warm highlights
  col = pow(max(col, 0.0) / 0.18, vec3(1.07)) * 0.18;          // a touch more contrast around mid-grey
  col = mix(vec3(dot(col, vec3(0.2126, 0.7152, 0.0722))), col, 1.08);   // and a little more colour
  float lm = dot(col, vec3(0.2126, 0.7152, 0.0722));
  vec3 moon = lm * vec3(0.66, 0.88, 1.3);
  col = mix(col, mix(moon, col, 0.25 + 0.5 * smoothstep(0.04, 0.3, lm)), 0.6 * uNight);
  col *= mix(1.0, 0.68, smoothstep(0.08, 0.5, r2));          // vignette
  float n = fract(sin(dot(floor(vUv * uRes) + uTime * 61.0, vec2(12.9898, 78.233))) * 43758.5453);
  col += (n - 0.5) * uGrain;
  gl_FragColor = vec4(max(col, 0.0), 1.0);
}
```

### 10.4 Injected snippets into built-in materials

* Fog chunk patches: see 9.1.
* Shadow floor chunk patch: see 9.3.
* `dithering_fragment` NaN guard: see 9.10.
* `backlit(mat, k)`: see 3.3.
* Plant translucency `frag` (2047-2050): `tr = pow(clamp(dot(normalize(vViewPosition), -directionalLights[0].direction), 0.0, 1.0), 2.0); reflectedLight.indirectDiffuse += diffuseColor.rgb * vec3(0.95, 1.05, 0.7) * (tr*0.55 + 0.12);`
* Plant leaf individuality `mapFrag` (2036-2046): per-leaf id `fract(sin(dot(vLeafId, vec3(12.9898, 78.233, 37.719)))*43758.5453)` where `vLeafId = vec3(aRoot, aPhase + aAmp*7.0)`; brown bruise spots on about half the leaves (cell size 2.5 mm: `cells = max(vec2(1), floor(vLeafSize/0.0025 + 0.5))`, `spot = step(0.99, h) * (1 - smoothstep(0.16, 0.4, length(f + (h - 0.995)*6.0))) * step(0.5, id)`, tint `*vec3(0.8, 0.52, 0.26)*0.8`) and dark algae specks on most (0.8 mm cells, `step(0.986, h2)` radius 0.12 to 0.36, colour `vec3(0.16, 0.2, 0.08)*0.35`, `step(0.25, id)`).
* Triplanar rock `mapFrag` (1771-1779):

```glsl
vec3 wn = normalize(inverseTransformDirection(vNormal, viewMatrix)); vec3 bw = pow(abs(wn), vec3(4.0)); bw /= (bw.x + bw.y + bw.z);
vec3 tp = vWPos * 22.0;
diffuseColor *= texture2D(map, tp.zy) * bw.x + texture2D(map, tp.xz) * bw.y + texture2D(map, tp.xy) * bw.z;
vec3 tq = tp * 0.11;   // the same grain sampled large gives broad mottling
float mot = dot((texture2D(map, tq.zy) * bw.x + texture2D(map, tq.xz) * bw.y + texture2D(map, tq.xy) * bw.z).rgb, vec3(0.333));
diffuseColor.rgb *= mix(0.6, 1.2, smoothstep(0.5, 0.92, mot));
diffuseColor.rgb = mix(diffuseColor.rgb, vec3(0.74), 0.2);   // water-worn
```

* Sand two-scale `mapFrag` (1193-1198): `q = mat2(0.8,-0.6,0.6,0.8) * vMapUv * 2.63 + vec2(0.37,0.11); a = texture(map, vMapUv), b = texture(map, q); w = 0.45 + 0.25*sin(vMapUv.x*0.9 + vMapUv.y*1.3); diffuseColor *= mix(a, b, w);`
* Ludwigia night fold (`pre`, 2414-2418): rotate the leaf pair about its node by `th = uFold*0.6`: `d = transformed - aNode.xyz; r = length(d.xz); nr = r*cos(th) - d.y*sin(th); ny = r*sin(th) + d.y*cos(th); transformed = aNode.xyz + vec3(dir.x*nr, ny, dir.y*nr)`.

## 11. Performance tricks

* Instancing: gravel (4 shapes), grit (2600), fallen leaves (3 shapes x 2 kinds), bubbles (90 and 90), scale flakes (90), burrow pellets; all plants of one type merged into one mesh (`frustumCulled = false` since they are large and shader-deformed).
* Pose throttling: bass skinned every 1st, 2nd or 3rd frame by camera distance; mouth interior/tongue/arches every 3rd frame when closed or far; gills hidden while the cover is shut; `computeVertexNormals` only on posed meshes.
* Shared geometry and textures per small-fish species (KIT), per-fish clone of positions only. Shader warm-up with hidden fish at load (3 frames).
* Quality tiers (1.4) gate AO, mirror, pixel ratio, shadow-map size, volume steps. Dynamic resolution loop.
* Mirror render target: 40 percent resolution, every other frame, shadow update off, oblique clip plane.
* AO pass hides transparent and alpha-test meshes (list refreshed every 150 frames).
* `Points` sprites for motes and sediment with a single shader; sediment is a ring buffer.
* Shadow pass skips fins and moss cards (`castShadow false`); mussel siphons skip shadows.
* Uniform arrays in shaders for fish bodies for the plants and shafts: 45 capsule slots (5 big bodies x 9 time samples) and 16 small-fish slots.
* Time-sliced AI: `watchdog` every 2 s; `STORM.check` once a minute; night spots updated with exponential smoothing; materials revisited for `envMapIntensity` once a second.
* NaN/Inf guards in shaders and in animation values (`isFinite` checks on `swim.erect`, `pecA`, `hyoid`, `slip`, `bank`).
* Texture generation is one-off at startup on the CPU (a few seconds): bass skin 2048x1024 (about 64 x 40 = 2.5k scales drawn), small fish skins at 2048x1024 each, sand 512, bark 768, wall 2048x768.

## 12. Port to SceneKit: checklist

Direct mappings:

| KSK technique | SceneKit equivalent | Notes |
|---|---|---|
| Ring-lofted fish mesh from profile arrays, super-ellipse sections | Build `SCNGeometrySource` (vertex, normal, uv, colour) and an element from a triangle index array in Swift once | Straight port; monotone cubic interpolation is plain math |
| CPU vertex bending every frame | Two options: update `SCNGeometrySource` each frame (`SCNGeometry` rebuild is slow), or better, a `SCNShadable` geometry shader modifier (`SCNShaderModifierEntryPointGeometry`) computing the same `lateral(x)` wave from a per-vertex rest-x and a few uniforms (`phase`, `amp`, `bend`) | Wave is analytic and cheap, the jaw/gill weights can be vertex colour channels or custom attributes; keeps CPU free for many fish. Recompute normals in the shader from the tangent angle `atan(dw)` (rotate the rest normal) instead of `computeVertexNormals` |
| Jaw, maxilla, gill flare, throat weights | Bake weights into vertex colours or a second UV set; apply rotation about the hinge in the same geometry modifier driven by `gape`, `flare` uniforms | Or use `SCNMorpher` (jaw closed, jaw open, gill flared) for the head only: simplest and robust |
| Procedural skin textures (canvas) | Paint in Swift with Core Graphics `CGContext` (radial gradients, same maths) or pre-render offline to PNG assets | The pass-1 colour field is per-pixel maths: do it in a compute-free CPU loop or in a Metal compute pass once. Scales via `CGContext` gradients is a 1:1 port |
| Bump/relief | `material.normal` map (convert the bump canvas to a normal map as KSK does for the clear coat) | SceneKit has no bump slot; use `normal` |
| Clear coat, iridescence, sheen | `SCNMaterial.lightingModel = .physicallyBased` has `clearcoat`? No: SceneKit PBR lacks clearcoat and iridescence | Fake with a second additive shell or a fragment shader modifier using a Fresnel term plus the env map; iridescence = hue shift by view angle via a shader modifier (`_surface.diffuse` or `_output.color`) |
| Roughness map | `material.roughness.contents` (use a texture) | Direct |
| Translucent fins with ray texture and backlit glow | `SCNMaterial` with texture in `diffuse` and `transparent`, `isDoubleSided = true`, `writesToDepthBuffer = false`, `blendMode = .alpha`, `.emission` using the same texture at 0.16 | Backlight term: fragment shader modifier adding `diffuse * vec3(1.15,1.05,0.7) * pow(clamp(dot(viewDir, -lightDir),0,1),3) * 0.8`. Fin grids built the same way and animated with the geometry modifier |
| Exp-squared fog tinted by height | `scene.fogColor`, `fogDensityExponent`, `fogStartDistance`, `fogEndDistance` (SceneKit fog is linear/exponential by exponent, no height gradient) | Rethink: implement as a fragment shader modifier on all materials (`_output.color.rgb = mix(.., fogColor*heightTint, factor)`), using world y. Gives the dark-low/bright-high haze |
| Caustics injected into lighting | Fragment shader modifier (`SCNShaderModifierEntryPointFragment`, or `.lightingModel` entry for the light accumulation) running the same 4-iteration `causticAt` on world xz and adding to `_output.color` or `_lightingContribution.diffuse` | Direct; needs world position (use `SCNShaderModifierEntryPointFragment` with `_surface.position` and the inverse view matrix, or pass a custom `uniform`) |
| Shadow floor (shadow never black) | Light `shadowColor` alpha (e.g. `UIColor(white: 0, alpha: 0.55)`) | Direct and simpler |
| Directional sun + hemisphere + rim | `SCNLight` `.directional` (castsShadow, `shadowMode = .deferred`, `shadowRadius`, `shadowSampleCount`), `.ambient`/`.probe` for hemisphere (use a probe for sky/ground tint), second directional for the rim | Environment: `scene.lightingEnvironment.contents` = a small cubemap rendered from the same colour gradient (top teal, mid dark, low sand) plus the lamp bar; `lightingEnvironment.intensity` per time of day |
| Time of day keys | Plain Swift array of keys and the same `dayAt` interpolation driving light intensity/colour, fog colour, caustic strength, back-wall brightness | Direct |
| Sand heightfield (`sandY`), mounds, mulm tint from contacts | Build the grid geometry once; vertex colours via source with `.color` semantic | Direct |
| Rocks/wood from noise-displaced icospheres and tubes | `SCNGeometry` built in Swift with the same fbm3; `SCNMaterial.diffuse` using the procedural textures; triplanar needs a shader modifier (or bake UVs from `atan2` as the source does) | Direct except triplanar |
| Instanced gravel/leaves | Clone `SCNNode`s with `flattenedClone()` per shape, or `SCNGeometry` with merged geometry; for thousands use one merged geometry per shape | No true GPU instancing in SceneKit; merge at build time |
| Plant sway shader with push | Geometry shader modifier with the same `aH`, `aPhase`, `aAmp`, `aRoot` attributes (store as extra vertex colour/UV channels, e.g. `texcoord1`, `color`), uniforms for time and the fish capsule arrays (SceneKit supports float array uniforms via `setValue(NSValue/Data)` and `uniform float[]`) | Direct. Keep 5 capsules x 9 history slots or simplify to 5 x 3 slots |
| Light shaft cards | `SCNPlane` nodes, additive blend, billboard constraint (`SCNBillboardConstraint` with `freeAxes = .Y`), texture alpha | Direct. The shadow-map lookup inside the card is hard in SceneKit: drop it or fake with fish-proximity thinning (pass fish positions to the shader) |
| Water surface shader | `SCNMaterial` with a fragment/surface shader modifier on a subdivided plane; geometry modifier for the 4-sine waves; Snell's window math is plain GLSL-to-MSL | Planar reflection needs `SCNRenderer` or a second `SCNView` offscreen render with a mirrored camera into a texture; sample as in the source; optional |
| Motes/sediment (Points) | `SCNParticleSystem` (birth rate, size variation, blend additive, `particleVelocity`, damping) or a custom `SCNGeometry` of `.point` primitives with `minimumPointScreenSpaceRadius` | Wake pull and per-point blur need a custom `SCNParticleEvent` or CPU update of geometry sources; particle system with a `SCNFieldVortex` or per-frame force fields from the fish positions is closest |
| Bubbles | `SCNParticleSystem` (sphere sprites, `sizeVariation`, velocity upward, `acceleration`, rest at surface via lifespan) | Direct |
| Scale flakes, sand kicks | `SCNParticleSystem` bursts at world positions | Direct |
| Boid schooling, state machine, hunger, ambush, strike | Plain Swift: port `updateSchool`, `think`, `setState` verbatim; drive `SCNNode.position/eulerAngles` each frame in `SCNSceneRendererDelegate.renderer(_:updateAtTime:)` | Direct; the numbers in section 6 are the tuning. Use a seeded generator for layout, system RNG for behaviour |
| Banking, momentum slip, kick-and-glide, saccade eyes | Same | Direct |
| Post: bloom | `SCNCamera.bloomIntensity = 0.27`, `bloomThreshold = 0.82`, `bloomBlurRadius` (approx. radius 0.5 mapped to a few points), `wantsHDR = true` | Direct |
| Post: depth of field | `SCNCamera.wantsDepthOfField`, `focusDistance`, `fStop` (map aperture 0.012 to fStop), `focalBlurSampleCount` | Direct. Update `focusDistance` per frame like the source |
| Post: tone mapping | `wantsHDR`, `SCNCamera.exposureOffset`, `minimumExposure`, `maximumExposure`, `whitePoint`; SceneKit tone mapping is a filmic curve already | Approximate ACES at exposure 1.05 |
| Post: vignette, grade, grain, chromatic fringe | `SCNCamera.vignettingIntensity/Power`, `colorFringeStrength/Intensity`, `contrast`, `saturation`, `grainIntensity/Scale/isMonochrome`; fine grade (teal shadows, warm highlights) via `colorGrading.contents` (a LUT image) | Direct; make a 1D/3D LUT PNG from the grade maths |
| Post: GTAO ambient occlusion | `SCNCamera.screenSpaceAmbientOcclusionIntensity`, `Radius`, `Bias`, `DepthThreshold`, `Normal threshold` (iOS 13+/tvOS where available) | Available as `SCNCamera.screenSpaceAmbientOcclusion*`; else bake vertex AO as the source also does for leaves and rocks |
| Motion blur on strike | `SCNCamera.motionBlurIntensity` ramped to 0.28 during strikes | Direct |
| Glass with Fresnel alpha | `SCNMaterial` transparent with `fresnelExponent = 4`, alpha 0.035 to 0.42 via a fragment shader modifier | `fresnelExponent` property alone gives the reflective rim; add alpha mix in a modifier |
| Back wall painted with blurred far plants | Pre-render the canvas offline (or in Swift) to a texture on a plane with `lightingModel = .constant`, `fog` off (SceneKit fog applies to all, so keep the plane at a depth where fog is negligible or disable in the shader) | Direct |
| Dynamic resolution | `SCNView.preferredFramesPerSecond` and `contentScaleFactor` adaption | Direct |

Need rethinking:

1. Clear coat, iridescence and sheen on fish skin (no SceneKit PBR slot). Use a shader modifier with a Fresnel and view-angle hue shift, or a second slightly larger transparent shell.
2. Height-tinted fog (SceneKit has only uniform fog). Fragment modifier everywhere.
3. Caustics on all materials (needs a shader modifier added to every material; keep a shared modifier string and a shared uniform for time).
4. Plant push by fish bodies (fish positions into shaders as arrays) and the 0.7 s spring-back history (store a ring buffer in Swift, upload as uniform arrays).
5. Per-frame CPU vertex deformation. Move to a geometry shader modifier driven by a handful of uniforms, otherwise many fish will bottleneck on CPU and SceneKit geometry updates.
6. Light shaft shadow-map lookup and the planar surface mirror: both are optional polish; skip or fake first.
7. Shadow floor: use shadow colour alpha rather than a custom lighting chunk.
8. Scale of the world: use the same metres (tank 1.2 x 0.45 x 0.45) and a camera with a similar field of view (35 degrees); SceneKit shadow `shadowMapSize`, `orthographicScale` should match `left -0.65 right 0.65 top 0.3 bottom -0.3, near 0.5 far 2.2`.
9. Fin transparency sorting: SceneKit sorts by node centre; set `renderingOrder` as the source uses `renderOrder = 2` for fins, and keep `writesToDepthBuffer = false`.
10. Texture generation cost: the 2048x1024 scale painting took seconds in JS; do it once in a background queue at launch or precompute offline per species and ship PNGs.

## 13. The five techniques most responsible for the page looking real

1. **Layered, painted skin with real scales and a per-scale clear coat.** A zonal colour field (back/flank/belly with fbm-warped boundaries), species pattern bands, then about 2.5k individually drawn overlapping scales tinted from the pattern beneath (so the pattern is not chopped up), a matching bump, a surface map that switches clear coat and roughness between scaled body and smooth head, and a clear-coat normal map from the scale relief plus iridescence. The glints break scale by scale instead of running as one smooth stripe.
2. **Caustics, shadow floor and depth-tinted fog applied inside every material's lighting.** The animated 4-iteration caustic pattern is added to `directDiffuse` on every surface (strength per material, slanted with depth, faded 40 percent toward the bottom, masked by floating leaves), shadows never go black (0.45 floor on fish), and exponential-squared fog is darker and bluer near the sand, brighter and warmer under the lamp. This is what turns a lit scene into "under water".
3. **Fish bodies that bend continuously with the cross-section rotating to follow the spine, plus a mouth, jaw and gill rig that actually opens.** Quadratic-amplitude travelling wave with the vertex rotated by `atan(dw/dx)`, speed-dependent frequency, kick-and-glide, banking, momentum slip, a coil before a strike, a jaw that really parts (duplicated lip column), gills and a cover that flare after the jaws shut, a head that tips up, eyes that saccade to the prey.
4. **Behaviour with believable timing.** Ambush from cover, reaction delays, stalk slower as the gap closes, strike with suction in the last 70 ms, schooling with alignment weighed above cohesion, C-start fright that spreads through the school, silver flash ripples, hunger cycles tied to time of day, never-quite-still hover with sculling pectorals. It feels alive because nothing is on a metronome (random per-fish phases and rates throughout).
5. **Translucent, backlit fins and plants that sway and part around the fish.** Fins are rayed membranes whose alpha falls toward the tips and glow warm when the light is behind them; plant leaves share a single vertex shader with a gusting current, root-phase-coherent swells, per-blade stiffness, translucency, and a spring-back push from the fish capsules with a 0.28 s decay and overshoot, so the whole scene visibly reacts to the animals.

Honourable mentions: the dark painted back wall full of blurred far plants and soft light wedges (gives depth behind the tank), the ACES-plus-bloom-plus-DOF-plus-teal/warm grade chain, and the extreme care with small contact cues (dark mulm and contact decals where objects meet sand, sediment kicks from fast tails, scale flakes, silt puffs).
