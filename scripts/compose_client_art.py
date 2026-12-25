#!/usr/bin/env python3
"""Compose the client's layered sprites into the flat 24x24 bitmaps the contract stores.

Source: the Firestore dump of their studio (51 layers, each tagged with one attribute).
Output:  script/data/client-art.json, one pixel string per token plus the layers used.

    python3 scripts/compose_client_art.py --tokens 14
"""
import argparse, hashlib, json, re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SRC = ROOT / "script/data/client-layers.json"
TRAITS = ROOT.parent / "frontend/src/lib/traits.json"
OUT = ROOT / "script/data/client-art.json"
PREVIEW = ROOT / "script/data/client-art-preview.png"

# Back to front, exactly as the client's randomizer stacks them. `main` sits ABOVE the body: it is
# what frames the character, and drawing it at the back hides it behind the body.
# Their full list also has background, hat and accessory; only these nine exist in the studio.
Z_ORDER = ["background", "ride", "cape", "body", "main", "clothes", "neck", "mouth", "eyes", "head"]

# what the empty canvas becomes; the contract has no alpha, so transparency is flattened
BACKGROUND = (0x0B, 0x0E, 0x14)

# which sealed slot each layer belongs to, so the art follows the trait table
LAYER_SLOT = {"body": 0, "clothes": 2, "eyes": 3, "head": 4, "mouth": 5, "neck": 6, "cape": 7, "ride": 8, "main": 9}


def parse_color(value: str):
    value = value.strip()
    if value.startswith("#"):
        h = value[1:]
        if len(h) == 3:
            h = "".join(c * 2 for c in h)
        return (int(h[0:2], 16), int(h[2:4], 16), int(h[4:6], 16))
    m = re.match(r"rgba?\(([^)]+)\)", value)
    if m:
        parts = [p.strip() for p in m.group(1).split(",")]
        r, g, b = (int(float(parts[i])) for i in range(3))
        a = float(parts[3]) if len(parts) > 3 else 1.0
        return (r, g, b) if a > 0 else None
    raise ValueError(f"unknown color {value!r}")


def load_layers():
    docs = json.loads(SRC.read_text())
    layers = []
    for d in docs:
        f = d["fields"]
        attrs = (f.get("attributes") or {}).get("arrayValue", {}).get("values") or []
        if not attrs:
            continue  # unlabelled drafts cannot be placed
        m = attrs[0]["mapValue"]["fields"]
        name = (m.get("name", {}).get("stringValue") or "").strip()
        value = (m.get("value", {}).get("stringValue") or "").strip()
        if not name:
            continue
        pal = [parse_color(p.get("stringValue", "")) for p in f["palette"]["arrayValue"]["values"]]
        px = json.loads(f["pixelData"]["stringValue"])
        layers.append({"id": d["name"].split("/")[-1], "layer": name, "value": value, "palette": pal, "pixels": px})
    return layers


def sealed_values():
    """The trait table decides which value each token has, so the art must follow it."""
    if not TRAITS.exists():
        return {}
    table = json.loads(TRAITS.read_text())
    out = {}
    for tok, entries in table.get("tokens", {}).items():
        out[int(tok)] = {e["slot"]: e["value"].lower() for e in entries}
    return out


def pick(layers, token, layer_name, sealed=None):
    """Prefer the value sealed for this token; fall back to a hash for tokens without a row."""
    pool = sorted((l for l in layers if l["layer"] == layer_name), key=lambda l: (l["value"], l["id"]))
    if not pool:
        return None
    if sealed and token in sealed and LAYER_SLOT.get(layer_name) in sealed[token]:
        want = sealed[token][LAYER_SLOT[layer_name]]
        match = [l for l in pool if l["value"].lower() == want]
        if match:
            return match[0]
    h = hashlib.sha256(f"{token}:{layer_name}".encode()).digest()
    return pool[int.from_bytes(h[:4], "big") % len(pool)]


def compose(layers, token, sealed=None):
    canvas = [[BACKGROUND for _ in range(24)] for _ in range(24)]
    used = {}
    for layer_name in Z_ORDER:
        sprite = pick(layers, token, layer_name, sealed)
        if not sprite:
            continue
        used[layer_name] = sprite["value"]
        for y, row in enumerate(sprite["pixels"]):
            for x, idx in enumerate(row):
                if idx == 0:
                    continue
                colour = sprite["palette"][idx]
                if colour is not None:
                    canvas[y][x] = colour
    return canvas, used


def to_hex(canvas):
    out = bytearray()
    for row in canvas:
        for r, g, b in row:
            out += bytes((r, g, b))
    return "0x" + out.hex()


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--tokens", type=int, default=14)
    args = ap.parse_args()

    layers = load_layers()
    sealed = sealed_values()
    tokens = []
    for t in range(1, args.tokens + 1):
        canvas, used = compose(layers, t, sealed)
        tokens.append({"id": t, "pixels": to_hex(canvas), "layers": used})

    OUT.write_text(json.dumps({"background": "#0b0e14", "zOrder": Z_ORDER, "tokens": tokens}, indent=1) + "\n")
    print(f"wrote {OUT} ({len(tokens)} tokens)")

    try:
        from PIL import Image
        cols = 7
        rows = (args.tokens + cols - 1) // cols
        sheet = Image.new("RGB", (cols * 24, rows * 24))
        for i, t in enumerate(range(1, args.tokens + 1)):
            canvas, _ = compose(layers, t, sealed)
            img = Image.new("RGB", (24, 24))
            img.putdata([c for row in canvas for c in row])
            sheet.paste(img, ((i % cols) * 24, (i // cols) * 24))
        sheet.resize((cols * 24 * 6, rows * 24 * 6), Image.NEAREST).save(PREVIEW)
        print(f"wrote {PREVIEW}")
    except ImportError:
        pass


if __name__ == "__main__":
    main()
