# Writes AppIcon.icon (Icon Composer layers): a sunset with sun and hills under a glass lens.
import json, math, os, sys

def svg(body):
    return ('<svg xmlns="http://www.w3.org/2000/svg" width="1024" height="1024" '
            'viewBox="0 0 1024 1024">' + body + '</svg>\n')

def grad(stops):
    return ('<defs><linearGradient id="g" gradientUnits="userSpaceOnUse" x1="0" y1="0" x2="0" y2="1024">'
            + "".join('<stop offset="%.2f" stop-color="%s"/>' % s for s in stops)
            + '</linearGradient></defs>')

def hill(base, height, center, width, stops):
    pts = " ".join("L%d %.1f" % (x, base - height * math.exp(-((x - center) / width) ** 2))
                   for x in range(0, 1025, 8))
    return svg(grad(stops) + '<path fill="url(#g)" d="M0 1024 %s L1024 1024 Z"/>' % pts)

def circle(x, y, r, color):
    return svg('<circle cx="%d" cy="%d" r="%d" fill="%s"/>' % (x, y, r, color))

# Sunset palette: gradient stops are (height on the canvas 0..1, color)
SKY = [(0, "#1d1654"), (0.34, "#6b2a7c"), (0.55, "#e0527a"), (0.72, "#ff9a52")]
SUN = [(0.28, "#ffe58a"), (0.45, "#ffab33")]
FAR = [(0.5, "#9a3b78"), (0.85, "#4a1f63")]
NEAR = [(0.48, "#3a1a55"), (0.9, "#120a26")]

# Lens presets: (opacity, translucency, refraction strength, refraction depth, rim width, shadow)
LENS = {"a": (0.22, 0.7, 0.0, 0.0, 16, 0.45), "b": (0.22, 0.7, 0.1, 0.2, 16, 0.45), "c": (0.26, 0.6, 0.0, 0.0, 26, 0.6)}

def build(out="AppIcon.icon", preset="a"):
    os.makedirs(out + "/Assets", exist_ok=True)
    opacity, translucency, strength, depth, rim, shade = LENS[preset]
    art = {
        "sky.svg": svg(grad(SKY) + '<rect width="1024" height="1024" fill="url(#g)"/>'),
        "sun.svg": svg(grad(SUN) + '<circle cx="640" cy="372" r="82" fill="url(#g)"/>'),
        "far.svg": hill(750, 225, 640, 190, FAR),
        "near.svg": hill(745, 255, 330, 220, NEAR),
        "lens.svg": circle(512, 512, 335, "#ffffff"),
        "rim.svg": svg('<circle cx="512" cy="512" r="%d" fill="none" stroke="#ffd9d0" stroke-width="%d"/>'
                       % (335 - rim // 2, rim)),
        "shade.svg": svg('<defs><radialGradient id="g" gradientUnits="userSpaceOnUse" cx="512" cy="536" r="385">'
                         '<stop offset="0.84" stop-color="#000" stop-opacity="%.2f"/>'
                         '<stop offset="1" stop-color="#000" stop-opacity="0"/></radialGradient></defs>'
                         '<path fill="url(#g)" fill-rule="evenodd" d="M127 536 a385 385 0 1 0 770 0 a385 385 0 1 0 -770 0 Z '
                         'M177 512 a335 335 0 1 0 670 0 a335 335 0 1 0 -670 0 Z"/>' % shade),
    }
    for name, data in art.items():
        open(out + "/Assets/" + name, "w").write(data)

    def layer(name, **extra):
        return dict({"name": name, "image-name": name + ".svg"}, **extra)

    def flat(name, layers, shadow):
        return {"name": name, "layers": layers, "specular": True,
                "shadow": {"kind": "neutral", "opacity": shadow},
                "translucency": {"enabled": False, "value": 0.5}}

    doc = {
        "features": ["refractivity"],
        "fill": {"linear-gradient": ["extended-srgb:0.11,0.09,0.33,1.0",
                                     "extended-srgb:0.07,0.04,0.15,1.0"]},
        # front to back
        "groups": [
            {"name": "lens", "layers": [layer("rim", glass=True), layer("lens", glass=True, opacity=opacity)],
             "specular": True, "blur-material": 0.0,
             "shadow": {"kind": "neutral", "opacity": 0.55},
             "translucency": {"enabled": True, "value": translucency},
             "refractivity": {"enabled": True, "strength": strength, "depth": depth}},
            {"name": "lens shadow", "layers": [layer("shade", glass=False)], "specular": False,
             "shadow": {"kind": "none", "opacity": 0.0},
             "translucency": {"enabled": False, "value": 0.5}},
            flat("near hill", [layer("near", glass=True)], 0.5),
            # The sky is artwork; it is hidden in tinted and clear looks so the system glass shows.
            flat("sun, far hill and sky", [layer("sun", glass=True), layer("far", glass=True),
                 layer("sky", glass=False, **{"hidden-specializations": [
                     {"value": False}, {"appearance": "tinted", "value": True}]})], 0.35),
        ],
        "supported-platforms": {"squares": ["iOS"]},
    }
    json.dump(doc, open(out + "/icon.json", "w"), indent=2)

if __name__ == "__main__":
    build(*sys.argv[1:])
