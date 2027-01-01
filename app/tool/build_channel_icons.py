# Builds the icons a channel can be given: every plain Solar icon, outline
# style, in a font of its own, with the set's tags to find them by (see
# build_icons.sh, which runs this). The server stores a channel's icon by its
# Solar name, so names must not change; the code points may, as nothing keeps
# them.
import json
import pathlib
import re
import sys

from fontTools.fontBuilder import FontBuilder
from fontTools.pens.ttGlyphPen import TTGlyphPen

from build_icons import EM, STYLE, glyph, outline, source

# Clear of the app's own icons, which start at 0xE000: HoverIcon picks its
# animation by code point.
FIRST = 0xEC00

# Words that mark another drawing of the same thing: `add-circle` beside
# `add`, `bell-2`, `minimalistic-magnifier`, `chat-square-dots`.
VARIANT = re.compile(r'minimalistic|square|circle|round|rounded|\d+')

# Here the shape is the subject, so circle and square aren't the same icon.
SHAPES = re.compile(
    r'(circle|square)-(dashed|dot|dot-dashed|bottom-down|bottom-up|top-down'
    r'|top-up)')


def concept(name):
    """What [name] draws, with the words that only pick a drawing left out."""
    if SHAPES.fullmatch(name):
        return name
    words = name.split('-')
    kept = [
        word for i, word in enumerate(words)
        # `rewind-10-seconds` counts seconds, not drawings.
        if not VARIANT.fullmatch(word) or words[i + 1:i + 2] == ['seconds']
    ]
    return '-'.join(kept) or name


def plain(names):
    """One name per concept, the plain one or else the shortest drawing,
    with every drawing of that concept."""
    drawings = {}
    for name in names:
        drawings.setdefault(concept(name), []).append(name)
    picked = {
        key if key in found else min(found, key=lambda n: (len(n), n)): found
        for key, found in drawings.items()
    }
    return dict(sorted(picked.items()))


def words(texts):
    """The lower-case words of [texts], each once, in order."""
    found = (w for text in texts for w in re.split(r'[^a-z0-9]+', text.lower()))
    return list(dict.fromkeys(w for w in found if w))


def keywords(icons, drawings):
    """Each icon's own search words and its group's, from the set's tags.

    An icon is found by the tags of the drawings left out too.
    """
    path = icons.parent / 'metadata-descriptions.json'
    about = {}
    for entry in json.loads(path.read_text()):
        about[entry['name']] = entry
        for alias in entry.get('deprecatedAliases', []):
            about.setdefault(alias['name'], entry)
    tags, topics = {}, {}
    for name, found in drawings.items():
        own = about.get(name, {})
        others = [about[n] for n in found if n in about and n != name]
        extra = words(
            text for entry in others for text in entry.get('tags', []))
        aliases = [
            alias['name']
            for entry in [own, *others]
            for alias in entry.get('deprecatedAliases', [])
        ]
        named = set(name.split('-'))
        tags[name] = [
            word
            for word in words([
                *own.get('tags', []),
                *(w for w in extra if not VARIANT.fullmatch(w)),
                *aliases,
            ])
            if word not in named
        ]
        topics[name] = words(
            [own.get('category', ''), *own.get('categoryTags', [])])
    return tags, topics


def build(icons, names, font_path):
    glyphs = {'.notdef': TTGlyphPen(None).glyph()}
    skipped = []
    for name in names:
        try:
            glyphs[name] = glyph(outline(source(icons, name, STYLE)))
        except Exception as error:  # picosvg raises what it likes
            skipped.append(f'{name} ({error})')
    drawn = [name for name in names if name in glyphs]
    codes = {name: FIRST + i for i, name in enumerate(drawn)}
    order = ['.notdef', *drawn]
    builder = FontBuilder(EM, isTTF=True)
    builder.setupGlyphOrder(order)
    builder.setupCharacterMap({codes[name]: name for name in drawn})
    builder.setupGlyf(glyphs)
    glyf = builder.font['glyf']
    builder.setupHorizontalMetrics(
        {name: (EM, getattr(glyf[name], 'xMin', 0)) for name in order})
    builder.setupHorizontalHeader(ascent=EM, descent=0)
    builder.setupNameTable(
        {'familyName': 'SolarChannels', 'styleName': 'Regular'})
    builder.setupOS2(
        sTypoAscender=EM, sTypoDescender=0, usWinAscent=EM, usWinDescent=0)
    builder.setupPost()
    builder.font['head'].created = builder.font['head'].modified = 0
    builder.font.recalcTimestamp = False
    builder.save(font_path)
    for line in skipped:
        print(f'skipped {line}')
    return codes


def write_dart(codes, tags, topics):
    # One constant for each group's words, shared by its icons.
    groups = {}
    for name in codes:
        text = ' '.join(topics[name])
        groups.setdefault(text, f'_topic{len(groups)}')
    constants = '\n'.join(
        f"const {label} = '{text}';" for text, label in groups.items())
    tag_entries = '\n'.join(
        f"  '{name}': '{' '.join(tags[name])}'," for name in codes)
    topic_entries = '\n'.join(
        f"  '{name}': {groups[' '.join(topics[name])]}," for name in codes)
    entries = '\n'.join(
        f"  '{name}': IconData(0x{code:x}, fontFamily: 'SolarChannels'),"
        for name, code in codes.items())
    pathlib.Path('lib/ui/theme/oc_channel_icons.dart').write_text(f'''\
// GENERATED by tool/build_channel_icons.py from the Solar icon set. Run
// tool/build_icons.sh.

import 'package:flutter/widgets.dart';

/// Every icon a channel can be given, by the name the server stores.
const Map<String, IconData> channelIconSet = {{
{entries}
}};

/// Words an icon is found by besides its name: the Solar set's tags.
const Map<String, String> channelIconTags = {{
{tag_entries}
}};

/// The words of each icon's group, which say less than its own tags.
const Map<String, String> channelIconTopics = {{
{topic_entries}
}};

{constants}
''')


def main():
    icons = pathlib.Path(sys.argv[1])
    path = pathlib.Path('assets/fonts/SolarChannels.ttf')
    drawings = plain(sorted(p.stem for p in (icons / STYLE).glob('*.mjs')))
    codes = build(icons, list(drawings), path)
    write_dart(codes, *keywords(icons, drawings))
    size = path.stat().st_size
    print(f'{len(codes)} channel icons, {path} is {size // 1024} KiB')


if __name__ == '__main__':
    main()
