# Requires Pillow: pip install pillow
import os, sys
from PIL import Image, ImageDraw

NEUTRAL_RAMP = [
    (0x2F, 0x30, 0x38), # 56  outline / deepest shadow
    (0x3C, 0x3E, 0x46), # 70
    (0x49, 0x4C, 0x54), # 84
    (0x5A, 0x5E, 0x65), # 101
    (0x6B, 0x70, 0x76), # 118
    (0x8A, 0x90, 0x91), # 145
    (0xA5, 0xA6, 0xA5), # 166
    (0xC7, 0xC4, 0xB4), # 199
    (0xFF, 0xFF, 0xFF), # 255 highlight
]

TROLL_CELLS = [
    ["TORSO METAL", "TORSO LEATHER", "HELM METAL", "HELM LEATHER"],
    ["R ARM METAL", "L ARM METAL",   "R GAUNTLET", "L GAUNTLET"],
    ["R GREAVE",    "L GREAVE",      "R BOOT",     "L BOOT"],
]

TROLL_EXTRA_CELLS = [
    ["MAIL TORSO",  "MAIL R ARM",   "MAIL L ARM",   "TUNIC / SHIRT"],
    ["HOOD",        "CAP",          "MASK",         "CLOAK BACK"],
    ["R LEGGING",   "L LEGGING",    "PANTS / LOIN", "ROBE / SKIRT"],
    ["R GLOVE",     "L GLOVE",      "R SHOE / LOW", "L SHOE / LOW"],
    ["BACKPACK",    "QUIVER",       "CLOTH R ARM",  "CLOTH L ARM"],
    # front straps: drawn over the chest, while BACKPACK and QUIVER draw behind the body
    ["PACK STRAPS", "QUIVER STRAP", "CLOAK FRONT",  "(unused)"],
]

OGRE_CELLS = [
    ["L TORSO MTL", "L TORSO LTH", "L HELM MTL", "L HELM LTH"],
    ["L GREAVES",   "L BOOTS",     "L R-GAUNT",  "L L-GAUNT"],
    ["R TORSO MTL", "R TORSO LTH", "R HELM MTL", "R HELM LTH"],
        ["R GREAVES",   "R BOOTS",     "R R-GAUNT",  "R L-GAUNT"],
]

# Ogre extra pieces (ogre_armor_extra.png for Blind Cave Ogres, ogre_regular_armor_extra.png
# for Ogres). Rows 0-3 are the large body (L), rows 4-7 the regular-size body (R), the same
# halves as OGRE_CELLS. Cell order must match EXTRA_ORDER in graphics_playing_goblins_beasts.txt
# (the layer coordinates were generated from it).
OGRE_EXTRA_CELLS = [
    ["L MAIL TORSO", "L CLOTH TORSO", "L ROBE/SKIRT", "L PANTS/LOIN"],
    ["L LEGGINGS",   "L CAP",         "L HOOD",       "L MASK"],
    ["L CLOAK BACK", "L BACKPACK",    "L QUIVER",     "L SHOES/LOW"],
    ["L R-GLOVE",    "L L-GLOVE",     "L PACK STRAPS", "L QUIVER STRAP"],
    ["R MAIL TORSO", "R CLOTH TORSO", "R ROBE/SKIRT", "R PANTS/LOIN"],
    ["R LEGGINGS",   "R CAP",         "R HOOD",       "R MASK"],
    ["R CLOAK BACK", "R BACKPACK",    "R QUIVER",     "R SHOES/LOW"],
    ["R R-GLOVE",    "R L-GLOVE",     "R PACK STRAPS", "R QUIVER STRAP"],
    # cloak fronts, added after the two halves: row 8 large body, row 9 regular-size body
    ["L CLOAK FRONT", "(unused)",     "(unused)",     "(unused)"],
    ["R CLOAK FRONT", "(unused)",     "(unused)",     "(unused)"],
]

OGRE_WIELD_CELLS = [
    ["SHIELD RH",     "SHIELD LH",     "BUCKLER RH",     "BUCKLER LH"],
    ["MAUL RH",       "MAUL LH",       "GREAT AXE RH",   "GREAT AXE LH"],
    ["2H SWORD RH",   "2H SWORD LH",   "HALBERD RH",     "HALBERD LH"],
    ["PIKE RH",       "PIKE LH",       "SPEAR RH",       "SPEAR LH"],
    ["BATTLE AXE RH", "BATTLE AXE LH", "WAR HAMMER RH",  "WAR HAMMER LH"],
    ["MACE RH",       "MACE LH",       "MSTR/FLAIL RH",  "MSTR/FLAIL LH"],
    ["SWORD 1H RH",   "SWORD 1H LH",   "SCIMITAR RH",    "SCIMITAR LH"],
    ["WHIP/SCRG RH",  "WHIP/SCRG LH",  "PICK 1H RH",     "PICK 1H LH"],
]

def crop_cell(img, tx, ty):
    return img.crop((tx * 32, ty * 32, (tx + 3) * 32, (ty + 2) * 32))

def build_troll_sil(troll_png):
    src = Image.open(troll_png).convert("RGBA")
    out = Image.new("RGBA", (96, 64), (0, 0, 0, 0))
    for tx, ty in [
        (9,4), (0,4), (3,4), (6,4), (0,6), (3,6), (12,6), (15,6), (12,4),
        (0,0), (0,2), (3,2), (6,2), (9,2), (12,2), (15,2), (15,4),
    ]:
        out.alpha_composite(crop_cell(src, tx, ty))
    return out

# base_y is the tile row of the creature's large body in vanilla ogres.png:
# 0 for the Blind Cave Ogre, 10 for the Ogre. Its regular-size body sits 4 rows below.
def build_ogre_sils(ogres_png, base_y=0):
    src = Image.open(ogres_png).convert("RGBA")
    large = Image.new("RGBA", (96, 64), (0, 0, 0, 0))
    for tx, ty in [(0, base_y), (3, base_y), (6, base_y)]:
        large.alpha_composite(crop_cell(src, tx, ty))
    reg = Image.new("RGBA", (96, 64), (0, 0, 0, 0))
    for tx, ty in [(0, base_y + 4), (3, base_y + 4), (6, base_y + 4)]:
        reg.alpha_composite(crop_cell(src, tx, ty))
    return large, reg

def make_guide(labels, row_sils, out_path):
    rows, cols = len(labels), len(labels[0])
    img = Image.new("RGBA", (cols * 96, rows * 64), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)
    for r in range(rows):
        for c in range(cols):
            x0, y0 = c * 96, r * 64
            img.alpha_composite(row_sils[r], (x0, y0))
            draw.rectangle([x0, y0, x0 + 95, y0 + 63], outline=(0, 220, 120, 110))
            draw.text((x0 + 3, y0 + 2), labels[r][c], fill=(220, 140, 255, 220))
    img.save(out_path)

def snap_neutral(png_path, snap_all=False):
    img = Image.open(png_path).convert("RGBA")
    w, h = img.size
    # Extra sheets (any *_extra.png) and --snap-all snap every cell so leather & cloth adapt too.
    # Matched by file name: the ogre extra sheets and ogre_wieldables are both 640 tall.
    if snap_all or "extra" in os.path.basename(png_path):
        skip_cells = set()
    else:
        skip_cells = {(1, 0), (3, 0), (1, 2), (3, 2)} if h == 256 else {(1, 0), (3, 0)}
    px = img.load()
    ramp_lum = [int(0.299*r + 0.587*g + 0.114*b) for r, g, b in NEUTRAL_RAMP]
    for y in range(h):
        for x in range(w):
            if (x // 96, y // 64) in skip_cells:
                continue
            r, g, b, a = px[x, y]
            if a < 16:
                continue
            lum = int(0.299*r + 0.587*g + 0.114*b)
            best = min(range(len(NEUTRAL_RAMP)), key=lambda i: abs(ramp_lum[i] - lum))
            nr, ng, nb = NEUTRAL_RAMP[best]
            px[x, y] = (nr, ng, nb, 255 if a > 192 else 128)
    img.save(png_path)
    print(f"Snapped metal cells to vanilla NEUTRAL ramp: {png_path}")

if __name__ == "__main__":
    if len(sys.argv) >= 3 and sys.argv[1] in ("--snap", "--snap-all"):
        snap_neutral(sys.argv[2], snap_all=(sys.argv[1] == "--snap-all"))
        sys.exit(0)
    if len(sys.argv) < 3:
        print("Usage: python make_beast_templates.py <DF_ROOT> <MOD_GRAPHICS_IMAGES_DIR>")
        print("   or: python make_beast_templates.py --snap <armor_png_path>")
        sys.exit(1)

    df_root, out_dir = sys.argv[1], sys.argv[2]
    os.makedirs(out_dir, exist_ok=True)
    base = os.path.join(df_root, "data", "vanilla", "vanilla_creatures_graphics", "graphics", "images")
    troll_sil = build_troll_sil(os.path.join(base, "troll", "troll_body.png"))
    ogre_l, ogre_r = build_ogre_sils(os.path.join(base, "ogres", "ogres.png"))

    make_guide(TROLL_CELLS, [troll_sil]*3, os.path.join(out_dir, "troll_armor_GUIDE.png"))
    make_guide(TROLL_EXTRA_CELLS, [troll_sil]*6, os.path.join(out_dir, "troll_armor_extra_GUIDE.png"))
    make_guide(OGRE_CELLS, [ogre_l, ogre_l, ogre_r, ogre_r], os.path.join(out_dir, "ogre_armor_GUIDE.png"))
    make_guide(OGRE_EXTRA_CELLS, [ogre_l]*4 + [ogre_r]*4 + [ogre_l, ogre_r], os.path.join(out_dir, "ogre_armor_extra_GUIDE.png"))

    # Ogre (not Blind Cave): same page layouts, its own silhouettes
    ogre2_l, ogre2_r = build_ogre_sils(os.path.join(base, "ogres", "ogres.png"), base_y=10)
    make_guide(OGRE_CELLS, [ogre2_l, ogre2_l, ogre2_r, ogre2_r], os.path.join(out_dir, "ogre_regular_armor_GUIDE.png"))
    make_guide(OGRE_EXTRA_CELLS, [ogre2_l]*4 + [ogre2_r]*4 + [ogre2_l, ogre2_r], os.path.join(out_dir, "ogre_regular_armor_extra_GUIDE.png"))
    make_guide(OGRE_WIELD_CELLS, [ogre_l]*8, os.path.join(out_dir, "ogre_wieldables_GUIDE.png"))

    for name, sz in [
        ("troll_armor.png", (384, 192)),
        ("troll_armor_extra.png", (384, 384)),
        ("ogre_armor.png", (384, 256)),
        ("ogre_armor_extra.png", (384, 640)),
        ("ogre_regular_armor.png", (384, 256)),
        ("ogre_regular_armor_extra.png", (384, 640)),
        ("ogre_wieldables.png", (384, 512)),
    ]:
        p = os.path.join(out_dir, name)
        if not os.path.exists(p):
            Image.new("RGBA", sz, (0, 0, 0, 0)).save(p)
    print("Created guides and blank armor sheets in", out_dir)