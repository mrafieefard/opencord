# Throwaway CI helper: vary.py ungated|skipdrop — edits the plugin in place.
import sys
p = 'packages/opencord_web_area/windows/opencord_web_area_plugin.cpp'
s = open(p).read()
for what in sys.argv[1:]:
    if what == 'ungated':
        old = '''  if (effect == DROPEFFECT_NONE) {
    // The page doesn't take files here.
    plugin_->Log("area " + std::to_string(id_) +
                 ": the page doesn't take files dropped there");
    drops->DragLeave();
    return;
  }
'''
        assert s.count(old) == 1, what
        s = s.replace(old, '')
    elif what == 'skipdrop':
        old = '  failed("Drop", drops->Drop(data.Get(), 0, at, &effect));\n'
        assert s.count(old) == 1, what
        s = s.replace(old, '  (void)effect;  // MUTATION: Drop skipped\n')
open(p, 'w').write(s)
print('varied:', sys.argv[1:])
