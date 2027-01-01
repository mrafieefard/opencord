# Builds the app's icon font from the Solar icon set (see build_icons.sh,
# which runs this). Each icon the app uses is listed in ICONS; the script
# writes the font, the Dart constants, and the phone's copy of both for
# plugin screens.
import pathlib
import re
import shutil
import subprocess
import sys

import pathops
from fontTools.fontBuilder import FontBuilder
from fontTools.pens.basePen import BasePen
from fontTools.pens.cu2quPen import Cu2QuPen
from fontTools.pens.transformPen import TransformPen
from fontTools.pens.ttGlyphPen import TTGlyphPen
from fontTools.svgLib.path import parse_path
from picosvg.svg import SVG

# The style of an icon at rest, and of one marked `*` (filled shapes).
STYLE = 'outline'
FILLED = 'bold'

# Dart constant -> Solar icon. `*` takes the filled style; `+off` strikes the
# icon through, for the one the set has no struck-through form of.
ICONS = {
    'accountCircle': 'user-circle',
    'activity': 'widget-2',
    'add': 'add',
    'addReaction': 'emoji-funny-circle',
    'alternateEmail': 'mention-circle',
    'arrowBack': 'arrow-left',
    'arrowDownward': 'arrow-down',
    'arrowDropDown': 'alt-arrow-down*',
    'arrowForward': 'arrow-right',
    'arrowUpward': 'arrow-up',
    'article': 'document-text',
    'attachFile': 'paperclip',
    'audioFile': 'file-audio',
    'badge': 'user-id',
    'bedtime': 'moon-sleep',
    'block': 'forbidden-circle',
    'bugReport': 'bug',
    'callEnd': 'end-call',
    'campaign': 'megaphone',
    'chat': 'chat-round-dots',
    'check': 'check',
    'chevronLeft': 'alt-arrow-left',
    'chevronRight': 'alt-arrow-right',
    'close': 'close',
    'closeFullscreen': 'minimize',
    'cloudOff': 'cloud-off',
    'cloudUpload': 'cloud-upload',
    'code': 'code',
    'contentCopy': 'copy',
    'contentCut': 'scissors',
    'contentPaste': 'clipboard-paste',
    'contrast': 'contrast',
    'createNewFolder': 'add-folder',
    'darkMode': 'moon',
    'dashboard': 'widget-4',
    'delete': 'trash-bin-minimalistic',
    'description': 'document',
    'desktopWindows': 'monitor',
    'dns': 'server',
    'dockToLeft': 'panel-left',
    'doneAll': 'check-read',
    'download': 'download-minimalistic',
    'dragIndicator': 'grip-vertical',
    'edit': 'pen',
    'emojiEvents': 'cup-star',
    'emojiFlags': 'flag',
    'emojiFoodBeverage': 'cup-hot',
    'emojiNature': 'leaf',
    'emojiObjects': 'lightbulb',
    'emojiPeople': 'user-hand-up',
    'emojiSymbols': 'hashtag-circle',
    'emojiTransportation': 'bus',
    'error': 'danger-circle',
    'expandLess': 'alt-arrow-up',
    'expandMore': 'alt-arrow-down',
    'extension': 'puzzle',
    'fingerprint': 'fingerprint',
    'folder': 'folder',
    'folderZip': 'folder-zip',
    'forum': 'dialog-2',
    'fullscreen': 'full-screen',
    'fullscreenExit': 'quit-full-screen',
    'gavel': 'gavel',
    'graphicEq': 'soundwave',
    'group': 'users-group-rounded',
    'headphones': 'headphones-round',
    'headsetOff': 'headphones-round+off',
    'history': 'history',
    'hourglassEmpty': 'hourglass',
    'image': 'gallery',
    'info': 'info-circle',
    'key': 'key',
    'keyboard': 'keyboard',
    'keyboardArrowDown': 'alt-arrow-down',
    'libraryMusic': 'music-library',
    'lightMode': 'sun',
    'link': 'link',
    'lock': 'lock-keyhole',
    'lockFilled': 'lock-keyhole*',
    'lockOpen': 'lock-keyhole-unlocked',
    'logout': 'logout-2',
    'mail': 'letter',
    'markChatRead': 'chat-round-check',
    'menu': 'hamburger-menu',
    'mic': 'microphone-large',
    'micOff': 'microphone-large-off',
    'monitor': 'monitor',
    'mood': 'smile-circle',
    'moreHoriz': 'menu-dots',
    'moreVert': 'menu-dots-vertical',
    'moveDown': 'login-3',
    'movie': 'clapperboard',
    'musicNote': 'music-note',
    'networkCheck': 'pulse',
    'notifications': 'bell',
    'notificationsOff': 'bell-off',
    'openInFull': 'maximize',
    'openInNew': 'square-share-line',
    'palette': 'palette',
    'pause': 'pause',
    'person': 'user',
    'personAdd': 'user-plus',
    'personRemove': 'user-minus',
    'pictureInPictureAlt': 'pip',
    'playArrow': 'play',
    'pushPin': 'pin',
    'queueMusic': 'playlist',
    'refresh': 'refresh',
    'remove': 'minus',
    'repeat': 'repeat',
    'repeatOne': 'repeat-one',
    'reply': 'reply',
    'rotateLeft': 'rotate-anticlockwise-2',
    'schedule': 'clock-circle',
    'screenShare': 'monitor',
    'search': 'magnifier',
    'send': 'plane',
    'settings': 'settings-minimalistic',
    # What `settings` turns into under the pointer.
    'settingsGear': 'settings',
    'shieldPerson': 'shield-user',
    'shuffle': 'shuffle',
    'signalCellularAlt': 'signal-high',
    'signalCellularAlt1Bar': 'signal-low',
    'signalCellularAlt2Bar': 'signal-medium',
    'skipNext': 'skip-next',
    'skipPrevious': 'skip-previous',
    'speaker': 'speaker',
    'speed': 'speedometer-middle',
    'star': 'star',
    'stop': 'stop',
    'stopScreenShare': 'monitor-off',
    'storage': 'database',
    'sync': 'restart',
    'tag': 'hashtag',
    'tune': 'tuning-2',
    'undo': 'undo-left',
    'upload': 'upload-minimalistic',
    'verifiedUser': 'shield-check',
    'verticalAlignTop': 'arrow-up-to-line',
    'videocam': 'videocamera',
    'videocamOff': 'videocamera-off',
    'visibility': 'eye',
    'visibilityOff': 'eye-closed',
    'volumeOff': 'volume-off',
    'volumeUp': 'volume-loud',
    'warning': 'danger-triangle',
    'webAsset': 'window-frame',
    'zoomIn': 'magnifier-zoom-in',
    'selectAll': 'text-selection',
}

# Font units per SVG unit: 24 of them make the em, so an icon of `size` fills
# a square of `size`, as `Icon` expects.
SCALE = 40
EM = 24 * SCALE
FIRST = 0xE000
CODES = pathlib.Path('tool/icon_codes.txt')


def code_points():
    """Every icon's code point, new ones given the next free number.

    An icon keeps its number for good, so that adding one moves no other.
    """
    lines = CODES.read_text().splitlines()
    codes = {}
    for line in lines:
        if line and not line.startswith('#'):
            name, code = line.split()
            codes[name] = int(code, 16)
    free = max(codes.values(), default=FIRST - 1) + 1
    for name in sorted(set(ICONS) - set(codes)):
        codes[name] = free
        lines.append(f'{name} {free:x}')
        free += 1
    CODES.write_text('\n'.join(lines) + '\n')
    return {name: codes[name] for name in ICONS}


def source(icons, name, style):
    text = (icons / style / f'{name}.mjs').read_text()
    return text[text.index('<svg'):text.rindex('</svg>') + 6]


def outline(svg):
    """The filled area of [svg] as one path, wound for TrueType."""
    area = pathops.Path()
    for shape in SVG.fromstring(svg).topicosvg().shapes():
        part = pathops.Path()
        parse_path(shape.d, part.getPen())
        part.simplify()
        area = pathops.op(area, part, pathops.PathOp.UNION)
    return area


def line(width):
    """The diagonal of the set's struck-through icons, [width] units thick."""
    return outline(
        '<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24">'
        f'<path d="M3 3L21 21" fill="none" stroke="black" stroke-width="{width}"'
        ' stroke-linecap="round"/></svg>')


def struck(area):
    cut = pathops.op(area, line(4.5), pathops.PathOp.DIFFERENCE)
    return pathops.op(cut, line(1.5), pathops.PathOp.UNION)


def glyph(area):
    pen = TTGlyphPen(None)
    flip = TransformPen(
        Cu2QuPen(pen, max_err=0.5, reverse_direction=True),
        (SCALE, 0, 0, -SCALE, 0, EM))
    area.draw(flip)
    return pen.glyph()


def build(icons, font_path):
    codes = code_points()
    names = sorted(ICONS, key=codes.get)
    glyphs = {'.notdef': TTGlyphPen(None).glyph()}
    for name in names:
        value = ICONS[name]
        style = FILLED if value.endswith('*') else STYLE
        base = value.removesuffix('*').removesuffix('+off')
        area = outline(source(icons, base, style))
        if value.endswith('+off'):
            area = struck(area)
        glyphs[name] = glyph(area)
    order = ['.notdef', *names]
    builder = FontBuilder(EM, isTTF=True)
    builder.setupGlyphOrder(order)
    builder.setupCharacterMap({codes[name]: name for name in names})
    builder.setupGlyf(glyphs)
    glyf = builder.font['glyf']
    builder.setupHorizontalMetrics(
        {name: (EM, getattr(glyf[name], 'xMin', 0)) for name in order})
    builder.setupHorizontalHeader(ascent=EM, descent=0)
    builder.setupNameTable({'familyName': 'Solar', 'styleName': 'Regular'})
    builder.setupOS2(
        sTypoAscender=EM, sTypoDescender=0, usWinAscent=EM, usWinDescent=0)
    builder.setupPost()
    # The same input gives the same bytes.
    builder.font['head'].created = builder.font['head'].modified = 0
    builder.font.recalcTimestamp = False
    builder.save(font_path)
    return codes


def write_dart(codes):
    constants = '\n'.join(
        f'  static const IconData {name} = '
        f'IconData(0x{codes[name]:x}, fontFamily: fontFamily);'
        for name in sorted(codes))
    pathlib.Path('lib/ui/theme/oc_icons.dart').write_text(f'''\
// GENERATED by tool/build_icons.py from the Solar icon set. Edit the list
// there and run tool/build_icons.sh.

import 'package:flutter/widgets.dart';

/// Solar icons, the only icon family the app uses.
abstract final class OcIcons {{
  static const String fontFamily = 'Solar';

{constants}
}}
''')


def write_phone(codes):
    """The phone draws plugin screens with the same icons and code points."""
    desktop = pathlib.Path('lib/features/plugins/plugin_icons.dart').read_text()
    pairs = re.findall(r"'([a-z_]+)': OcIcons\.(\w+),", desktop)
    entries = '\n'.join(
        f"  '{plugin}': IconData(0x{codes[name]:x}, fontFamily: 'Solar'),"
        for plugin, name in pairs)
    package = pathlib.Path('packages/opencord_plugin_host')
    pathlib.Path(package / 'lib/src/plugin_icons.dart').write_text(f'''\
// GENERATED by tool/build_icons.py from the desktop's list.

import 'package:flutter/widgets.dart';

/// The {len(pairs)} icons available to plugins (§12.3), from the Solar icon
/// set, which the app drawing them declares as `Solar`. A copy of the
/// desktop's `pluginIcons` (`app/lib/features/plugins/plugin_icons.dart`);
/// a desktop test keeps the two the same. Constants, so a release build can
/// tree-shake the font.
const Map<String, IconData> pluginIconGlyphs = {{
{entries}
}};
''')
    shutil.copy('assets/fonts/Solar.ttf', package / 'lib/fonts/Solar.ttf')


# Icons that change between two states (mic, muted mic). The app animates
# the change by drawing only what differs: `sweep` wipes one state into the
# other along the strike's diagonal; `pop` scales the added shape in and the
# removed one out. (Dart constant of the plain icon, of the other, mode.)
STATES = [
    ('mic', 'micOff', 'sweep'),
    ('headphones', 'headsetOff', 'sweep'),
    ('volumeUp', 'volumeOff', 'sweep'),
    ('screenShare', 'stopScreenShare', 'sweep'),
    ('videocam', 'videocamOff', 'pop'),
    ('notifications', 'notificationsOff', 'pop'),
]


class _Data(BasePen):
    """A path as flat numbers: 0 move, 1 line, 2 cubic, 3 close, then points.

    Quadratics are raised to cubics, so Dart has one curve to draw.
    """

    def __init__(self):
        super().__init__(None)
        self.data = []
        self.at = (0, 0)

    def _moveTo(self, p):
        self.data += [0, *p]
        self.at = p

    def _lineTo(self, p):
        self.data += [1, *p]
        self.at = p

    def _curveToOne(self, a, b, p):
        self.data += [2, *a, *b, *p]
        self.at = p

    def _qCurveToOne(self, c, p):
        (x0, y0), (cx, cy), (x1, y1) = self.at, c, p
        self._curveToOne(
            (x0 + 2 / 3 * (cx - x0), y0 + 2 / 3 * (cy - y0)),
            (x1 + 2 / 3 * (cx - x1), y1 + 2 / 3 * (cy - y1)), p)

    def _closePath(self):
        self.data.append(3)

    def _endPath(self):
        self.data.append(3)


def numbers(area):
    pen = _Data()
    area.draw(pen)
    return pen.data


def dart_list(values):
    text = ', '.join(
        f'{v:.2f}'.rstrip('0').rstrip('.') for v in values)
    return f'[{text}]'


def sweep_range(*areas):
    """The span of x + y the shapes cover: where the wipe starts and ends."""
    sums = []
    for area in areas:
        for _, points in area.segments:
            sums += [x + y for x, y in points if (x, y) != (None, None)]
    return min(sums), max(sums)


def write_states(icons):
    pathlib.Path('lib/ui/theme/oc_icon_states.dart').write_text(
        _states_dart(icons))


def _states_dart(icons):
    D = pathops.PathOp
    entries = []
    for plain, other, mode in STATES:
        shapes = []
        for name in (plain, other):
            value = ICONS[name]
            style = FILLED if value.endswith('*') else STYLE
            base = value.removesuffix('*').removesuffix('+off')
            area = outline(source(icons, base, style))
            if value.endswith('+off'):
                area = struck(area)
            shapes.append(area)
        a, b = shapes
        if mode == 'sweep':
            changed = pathops.op(
                pathops.op(a, b, D.DIFFERENCE),
                pathops.op(b, a, D.DIFFERENCE), D.UNION)
            low, high = sweep_range(changed)
            fields = (f'sweepFrom: {low:.2f}, sweepTo: {high:.2f}, '
                      f'plain: {dart_list(numbers(a))}, '
                      f'other: {dart_list(numbers(b))}')
        else:
            fields = (
                f'common: {dart_list(numbers(pathops.op(a, b, D.INTERSECTION)))}, '
                f'removed: {dart_list(numbers(pathops.op(a, b, D.DIFFERENCE)))}, '
                f'added: {dart_list(numbers(pathops.op(b, a, D.DIFFERENCE)))}')
        entries.append(
            f'  (OcIcons.{plain}, OcIcons.{other}, '
            f'IconStates(sweep: {str(mode == "sweep").lower()}, {fields})),')
    return f'''\
// GENERATED by tool/build_icons.py: the shapes that differ between an icon
// and its other state, in a 24 unit square. Edit STATES there and run
// tool/build_icons.sh.
// ignore_for_file: lines_longer_than_80_chars

import 'package:flutter/widgets.dart';

import 'package:opencord/ui/theme/oc_icons.dart';

/// Path data: 0 move, 1 line, 2 cubic, 3 close, each followed by its points.
typedef PathData = List<double>;

/// What differs between an icon and its other state.
///
/// A [sweep] holds both whole shapes and the span of x + y the wipe crosses;
/// otherwise the shared shape and what each state alone adds.
class IconStates {{
  const IconStates({{
    required this.sweep,
    this.sweepFrom = 0,
    this.sweepTo = 0,
    this.plain = const [],
    this.other = const [],
    this.common = const [],
    this.removed = const [],
    this.added = const [],
  }});

  final bool sweep;
  final double sweepFrom;
  final double sweepTo;
  final PathData plain;
  final PathData other;
  final PathData common;
  final PathData removed;
  final PathData added;
}}

/// The icon pairs: plain, other, and the shapes between them.
final List<(IconData, IconData, IconStates)> iconStates = [
{chr(10).join(entries)}
];
'''


# Icons that move in pieces on hover (hover_icon.dart): each is cut into
# parts, in the order the animation expects. A part is the area of an SVG
# element (`el`), a piece of one cut at a line (`above`, `below`), or the
# inside of one of its contours (`hole`).
def _elements(icons, name):
    shapes = SVG.fromstring(source(icons, name, STYLE)).topicosvg().shapes()
    out = []
    for shape in shapes:
        area = pathops.Path()
        parse_path(shape.d, area.getPen())
        area.simplify()
        out.append(area)
    return out


def _rect(x0, y0, x1, y1):
    path = pathops.Path()
    pen = path.getPen()
    pen.moveTo((x0, y0))
    pen.lineTo((x1, y0))
    pen.lineTo((x1, y1))
    pen.lineTo((x0, y1))
    pen.closePath()
    return path


def _cut(area, y0, y1):
    return pathops.op(area, _rect(-1, y0, 25, y1), pathops.PathOp.INTERSECTION)


def _hole(area, index):
    return list(area.contours)[index]


def _swatch(area, index):
    """A swatch's outline (1.5 wide, round) and its whole area, from the
    inside edge the set draws it with."""
    inside = pathops.Path(_hole(area, index))
    inside.simplify()
    ring = pathops.Path(inside)
    ring.stroke(3.0, pathops.LineCap.ROUND_CAP, pathops.LineJoin.ROUND_JOIN, 4)
    ring.convertConicsToQuads(0.05)
    whole = _union(ring, inside)
    return [pathops.op(whole, inside, pathops.PathOp.DIFFERENCE), whole]


def _union(*areas):
    result = areas[0]
    for area in areas[1:]:
        result = pathops.op(result, area, pathops.PathOp.UNION)
    return result


def _parts(icons):
    el = {}

    def e(name):
        if name not in el:
            el[name] = _elements(icons, name)
        return el[name]

    lock, bell, palette = e('lock-keyhole'), e('bell'), e('palette')
    code, shield = e('code'), e('shield-user')
    upload, group = e('upload-minimalistic'), e('users-group-rounded')
    invite = e('user-plus')
    speaker = e('speaker')[0]
    cones = _rect(7, 3.5, 17, 20.5)
    return {
        # cabinet, tweeter, woofer
        'speaker': [
            pathops.op(speaker, cones, pathops.PathOp.DIFFERENCE),
            _cut(pathops.op(speaker, cones, pathops.PathOp.INTERSECTION), -1, 11),
            _cut(pathops.op(speaker, cones, pathops.PathOp.INTERSECTION), 11, 25),
        ],
        # slash, left bracket, right bracket
        'code': [code[0], code[2], code[1]],
        # head, body, shield
        'shieldPerson': [shield[0], shield[1], shield[2]],
        # the top rack
        'dns': [_cut(e('server')[0], -1, 11.75)],
        # arrow, tray
        'upload': [upload[0], upload[1]],
        # head, the one behind's head, body, the one behind's body
        'group': [group[0], group[1], group[2], group[3]],
        # head, plus, body with the ring round the plus
        'personAdd': [invite[0], invite[1], invite[2]],
        # bubble, then the three dots
        'chat': [e('chat-round-dots')[3], *e('chat-round-dots')[:3]],
        # head, body
        'person': [e('user')[0], e('user')[1]],
        # shackle, body with its keyhole
        'lock': [_cut(lock[1], -1, 9.25),
                 _union(_cut(lock[1], 9.25, 25), lock[0])],
        # body, clapper
        'bell': [_cut(bell[0], -1, 19.75), _cut(bell[0], 19.75, 25)],
        # case, then the ten keys
        'keyboard': [e('keyboard')[10], *e('keyboard')[:10]],
        # tick, shield
        'verifiedUser': [e('shield-check')[0], e('shield-check')[1]],
        # stem, dot, ring
        'info': [e('info-circle')[0], e('info-circle')[1], e('info-circle')[2]],
        # the three swatches of the fan, left, middle and bottom, each as its
        # outline and then its whole area, then the dash in the first
        'palette': [*_swatch(palette[0], 1), *_swatch(palette[0], 2),
                    *_swatch(palette[0], 3), _hole(palette[0], 4)],
    }


def write_parts(icons):
    entries = []
    for name, areas in _parts(icons).items():
        parts = ',\n    '.join(dart_list(numbers(a)) for a in areas)
        entries.append(f"  '{name}': [\n    {parts},\n  ],")
    body = '\n'.join(entries)
    pathlib.Path('lib/ui/theme/oc_icon_parts.dart').write_text(f'''\
// GENERATED by tool/build_icons.py: icons cut into the parts that move on
// hover, in a 24 unit square. Edit PARTS there and run tool/build_icons.sh.
// ignore_for_file: lines_longer_than_80_chars

/// Path data: 0 move, 1 line, 2 cubic, 3 close, each followed by its points.
typedef PartData = List<double>;

/// Each icon's parts, in the order `tool/build_icons.py` lists them.
const Map<String, List<PartData>> iconParts = {{
{body}
}};
''')


def main():
    icons = pathlib.Path(sys.argv[1])
    codes = build(icons, 'assets/fonts/Solar.ttf')
    write_dart(codes)
    write_phone(codes)
    write_states(icons)
    write_parts(icons)
    size = pathlib.Path('assets/fonts/Solar.ttf').stat().st_size
    print(f'{len(codes)} icons, assets/fonts/Solar.ttf is {size // 1024} KiB')


if __name__ == '__main__':
    main()
